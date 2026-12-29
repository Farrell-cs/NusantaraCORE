// Tiny Tapeout Mixed-Signal Analog Peripheral Test Suite (0x4000_0000)
// Pure Verilog-2001, synchronous active-low reset, 2-FF async synchronizers.
//
// Register map (word-aligned offsets):
//   0x00 AFE_CTRL   (RW)    : [0] SAR_START(SC), [1] SAR_IRQ_EN, [2] COMP_EDGE_IRQ_EN,
//                             [3] SAR_WAIT_SLEEP, [7:4] SAR_SETTLE_SHIFT, [10:8] PGA_GAIN/GPIO_OUT
//   0x04 AFE_STATUS (RO/W1C): [0] SAR_BUSY, [1] SAR_EOC(W1C/clr-on-rd), [2] COMP_SYNC,
//                             [3] COMP_RISE(W1C), [4] CPU_SLEEP
//   0x08 SAR_DATA   (RO)    : [9:0] 10-bit SAR ADC result (read clears SAR_EOC)
//   0x0C DAC_DATA   (RW)    : [9:0] 10-bit 1st-order Sigma-Delta PDM DAC code
//   0x10 PWM_CTRL   (RW)    : [9:0] PWM_DUTY, [15] PWM_EN
//   0x14 UART_TX    (RW)    : W:[7:0] TX byte (8N1), R:[0] TX_BUSY, [1] RX_SYNC
//   0x18 UART_DIV   (RW)    : [15:0] Baud divider (default 434 = 115200 @ 50 MHz)
//   0x1C GPIO       (RW)    : R:[3:0] gpio_in_sync, [6:4] gpio_out_o; W:[2:0] gpio_out_o
//   0x20 TIMER_CNT  (RO)    : [23:0] Free-running cycle counter
//   0x24 TIMER_CMP  (RW)    : [23:0] CMP_VAL, [30] TIMER_EN, [31] TIMER_IRQ_PENDING(W1C)
//   0x28 SPI_AUX    (RW)    : W:[7:0] TX_BYTE, [8] CS_HOLD; R:[7:0] RX_BYTE, [8] AUX_BUSY

module tt_analog_periph (
    input  wire        clk,
    input  wire        rst_n,

    // CPU MMIO bus
    input  wire        req_i,
    input  wire        we_i,
    input  wire [3:0]  wstrb_i,
    input  wire [7:0]  addr_i,
    input  wire [31:0] wdata_i,
    output reg  [31:0] rdata_o,
    output reg         ready_o,

    // Async external inputs + CPU sleep status
    input  wire        comp_in_i,
    input  wire        irq_ext_in_i,
    input  wire        uart_rx_i,
    input  wire [3:0]  gpio_in_i,
    input  wire        cpu_sleep_i,

    // Registered peripheral outputs
    output reg         uart_tx_o,
    output reg         dac_pdm_o,
    output reg         pwm_out_o,
    output reg         sar_sample_en_o,
    output reg  [2:0]  gpio_out_o,

    // Interrupt outputs to CPU
    output wire        irq_adc_o,
    output wire        irq_ext_o,
    output wire        irq_timer_o,

    // Auxiliary SPI interface to tt_qspi_ctrl
    output reg         aux_req_o,
    output reg         aux_cs_hold_o,
    output reg  [7:0]  aux_tx_data_o,
    input  wire [7:0]  aux_rx_data_i,
    input  wire        aux_done_i,
    input  wire        aux_busy_i
);

    localparam [1:0] SAR_IDLE       = 2'd0;
    localparam [1:0] SAR_WAIT_SLEEP = 2'd1;
    localparam [1:0] SAR_SAMPLE     = 2'd2;
    localparam [1:0] SAR_CONVERT    = 2'd3;

    // 2-FF metastability synchronizers
    reg       comp_ff1, comp_sync, comp_prev;
    reg       irq_ext_ff1, irq_ext_sync;
    reg       uart_rx_ff1, uart_rx_sync;
    reg [3:0] gpio_in_ff1, gpio_in_sync;

    // AFE / 10-bit Hardware SAR ADC
    reg       sar_irq_en;
    reg       comp_edge_irq_en;
    reg       sar_wait_sleep;
    reg [3:0] sar_settle_shift;
    reg [1:0] sar_state;
    reg       sar_eoc;
    reg       comp_rise;
    reg [9:0]  sar_data;
    reg [9:0]  sar_mask;
    reg [12:0] sar_cnt;

    // 10-bit Sigma-Delta PDM DAC
    reg [9:0] dac_data;
    reg [9:0] pdm_acc;

    // 10-bit PWM (shares timer_cnt[9:0] ramp to save 10 FFs + incrementer)
    reg [9:0] pwm_duty;
    reg       pwm_en;

    // 8N1 UART TX (uart_bit_cnt != 0 indicates busy)
    reg [15:0] uart_div;
    reg [15:0] uart_baud_cnt;
    reg [7:0]  uart_shift;
    reg [3:0]  uart_bit_cnt;

    // 24-bit Free-running Timer
    reg [23:0] timer_cnt;
    reg [23:0] timer_cmp;
    reg        timer_en;
    reg        timer_irq_pending;

    // Aux SPI busy shadow
    reg        aux_busy_shadow;

    wire _unused = &{1'b0, addr_i[1:0], wdata_i[29:24]};

    wire       bus_fire = req_i && !ready_o;
    wire       bus_wr   = bus_fire && we_i && (|wstrb_i);
    wire [5:0] reg_idx  = addr_i[7:2];

    wire sar_busy        = (sar_state != SAR_IDLE);
    wire uart_tx_busy    = (uart_bit_cnt != 4'd0);
    wire comp_rise_pulse = comp_sync && !comp_prev;

    // 1-bit settle completion mux: fires after exactly 1 << (shift + 2) cycles (4 to 4,096)
    reg sar_step_done;
    always @(*) begin
        case (sar_settle_shift)
            4'd0:    sar_step_done = sar_cnt[2];
            4'd1:    sar_step_done = sar_cnt[3];
            4'd2:    sar_step_done = sar_cnt[4];
            4'd3:    sar_step_done = sar_cnt[5];
            4'd4:    sar_step_done = sar_cnt[6];
            4'd5:    sar_step_done = sar_cnt[7];
            4'd6:    sar_step_done = sar_cnt[8];
            4'd7:    sar_step_done = sar_cnt[9];
            4'd8:    sar_step_done = sar_cnt[10];
            4'd9:    sar_step_done = sar_cnt[11];
            default: sar_step_done = sar_cnt[12];
        endcase
    end

    wire [9:0] sar_resolved = comp_sync ? sar_data : (sar_data & ~sar_mask);

    // 10-bit 1st-order Sigma-Delta PDM accumulator
    wire [9:0]  active_dac_code = sar_busy ? sar_data : dac_data;
    wire [10:0] pdm_sum         = {1'b0, pdm_acc} + {1'b0, active_dac_code};

    // Interrupt outputs
    assign irq_adc_o   = sar_eoc && sar_irq_en;
    assign irq_ext_o   = irq_ext_sync || (comp_rise && comp_edge_irq_en);
    assign irq_timer_o = timer_irq_pending;

    // Combinational read mux (driven directly from registers; addr_i is registered in CPU)
    always @(*) begin
        case (reg_idx)
            6'd0:    rdata_o = {21'd0, gpio_out_o, sar_settle_shift, sar_wait_sleep,
                                comp_edge_irq_en, sar_irq_en, 1'b0};
            6'd1:    rdata_o = {27'd0, cpu_sleep_i, comp_rise, comp_sync, sar_eoc, sar_busy};
            6'd2:    rdata_o = {22'd0, sar_data};
            6'd3:    rdata_o = {22'd0, dac_data};
            6'd4:    rdata_o = {16'd0, pwm_en, 5'd0, pwm_duty};
            6'd5:    rdata_o = {30'd0, uart_rx_sync, uart_tx_busy};
            6'd6:    rdata_o = {16'd0, uart_div};
            6'd7:    rdata_o = {25'd0, gpio_out_o, gpio_in_sync};
            6'd8:    rdata_o = {8'd0, timer_cnt};
            6'd9:    rdata_o = {timer_irq_pending, timer_en, 6'd0, timer_cmp};
            6'd10:   rdata_o = {23'd0, (aux_busy_i || aux_busy_shadow), aux_rx_data_i};
            default: rdata_o = 32'd0;
        endcase
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            ready_o           <= 1'b0;
            comp_ff1          <= 1'b0;
            comp_sync         <= 1'b0;
            comp_prev         <= 1'b0;
            irq_ext_ff1       <= 1'b0;
            irq_ext_sync      <= 1'b0;
            uart_rx_ff1       <= 1'b1;
            uart_rx_sync      <= 1'b1;
            gpio_in_ff1       <= 4'd0;
            gpio_in_sync      <= 4'd0;
            sar_irq_en        <= 1'b0;
            comp_edge_irq_en  <= 1'b0;
            sar_wait_sleep    <= 1'b0;
            sar_settle_shift  <= 4'd2;
            sar_state         <= SAR_IDLE;
            sar_eoc           <= 1'b0;
            comp_rise         <= 1'b0;
            sar_data          <= 10'd0;
            sar_mask          <= 10'd0;
            sar_cnt           <= 13'd1;
            sar_sample_en_o   <= 1'b0;
            dac_data          <= 10'd0;
            pdm_acc           <= 10'd0;
            dac_pdm_o         <= 1'b0;
            pwm_duty          <= 10'd0;
            pwm_en            <= 1'b0;
            pwm_out_o         <= 1'b0;
            uart_div          <= 16'd434;
            uart_baud_cnt     <= 16'd1;
            uart_shift        <= 8'hFF;
            uart_bit_cnt      <= 4'd0;
            uart_tx_o         <= 1'b1;
            gpio_out_o        <= 3'd0;
            timer_cnt         <= 24'd0;
            timer_cmp         <= 24'd0;
            timer_en          <= 1'b0;
            timer_irq_pending <= 1'b0;
            aux_req_o         <= 1'b0;
            aux_cs_hold_o     <= 1'b0;
            aux_tx_data_o     <= 8'd0;
            aux_busy_shadow   <= 1'b0;
        end else begin
            ready_o   <= 1'b0;
            aux_req_o <= 1'b0;

            // 2-FF async input synchronizers
            comp_ff1     <= comp_in_i;
            comp_sync    <= comp_ff1;
            comp_prev    <= comp_sync;
            irq_ext_ff1  <= irq_ext_in_i;
            irq_ext_sync <= irq_ext_ff1;
            uart_rx_ff1  <= uart_rx_i;
            uart_rx_sync <= uart_rx_ff1;
            gpio_in_ff1  <= gpio_in_i;
            gpio_in_sync <= gpio_in_ff1;

            if (comp_rise_pulse) begin
                comp_rise <= 1'b1;
            end

            if (aux_done_i) begin
                aux_busy_shadow <= 1'b0;
            end

            // 1st-order Sigma-Delta PDM DAC
            pdm_acc   <= pdm_sum[9:0];
            dac_pdm_o <= pdm_sum[10];

            // 24-bit free-running cycle timer + shared 10-bit PWM ramp
            timer_cnt <= timer_cnt + 24'd1;
            pwm_out_o <= pwm_en && (timer_cnt[9:0] < pwm_duty);
            if (timer_en && (timer_cnt == timer_cmp)) begin
                timer_irq_pending <= 1'b1;
            end

            // 8N1 UART TX engine (1 bit period = uart_div clk cycles; down-counter avoids 16b >=)
            if (uart_tx_busy) begin
                if (uart_baud_cnt[15:1] == 15'd0) begin
                    uart_baud_cnt <= uart_div;
                    uart_bit_cnt  <= uart_bit_cnt - 4'd1;
                    if (uart_bit_cnt == 4'd1) begin
                        uart_tx_o <= 1'b1;
                    end else begin
                        uart_tx_o  <= uart_shift[0];
                        uart_shift <= {1'b1, uart_shift[7:1]};
                    end
                end else begin
                    uart_baud_cnt <= uart_baud_cnt - 16'd1;
                end
            end

            // 10-bit Hardware SAR ADC FSM
            case (sar_state)
                SAR_IDLE: begin
                    sar_sample_en_o <= 1'b0;
                end

                SAR_WAIT_SLEEP: begin
                    if (cpu_sleep_i) begin
                        sar_sample_en_o <= 1'b1;
                        sar_cnt         <= 13'd1;
                        sar_state       <= SAR_SAMPLE;
                    end
                end

                SAR_SAMPLE: begin
                    if (sar_step_done) begin
                        sar_sample_en_o <= 1'b0;
                        sar_data        <= 10'b10_0000_0000;
                        sar_mask        <= 10'b10_0000_0000;
                        sar_cnt         <= 13'd1;
                        sar_state       <= SAR_CONVERT;
                    end else begin
                        sar_cnt <= sar_cnt + 13'd1;
                    end
                end

                SAR_CONVERT: begin
                    if (sar_step_done) begin
                        sar_cnt <= 13'd1;
                        if (sar_mask[0]) begin
                            sar_data  <= sar_resolved;
                            sar_eoc   <= 1'b1;
                            sar_state <= SAR_IDLE;
                        end else begin
                            sar_data <= sar_resolved | {1'b0, sar_mask[9:1]};
                            sar_mask <= {1'b0, sar_mask[9:1]};
                        end
                    end else begin
                        sar_cnt <= sar_cnt + 13'd1;
                    end
                end

                default: begin
                    sar_state <= SAR_IDLE;
                end
            endcase

            // MMIO bus handling (1-cycle registered ready_o)
            if (bus_fire) begin
                ready_o <= 1'b1;
                if (!we_i) begin
                    if (reg_idx == 6'd2) begin
                        sar_eoc <= 1'b0;
                    end
                end else if (bus_wr) begin
                    case (reg_idx)
                        6'd0: begin // AFE_CTRL
                            sar_irq_en       <= wdata_i[1];
                            comp_edge_irq_en <= wdata_i[2];
                            sar_wait_sleep   <= wdata_i[3];
                            sar_settle_shift <= wdata_i[7:4];
                            gpio_out_o       <= wdata_i[10:8];
                            if (wdata_i[0] && (sar_state == SAR_IDLE)) begin
                                sar_eoc <= 1'b0;
                                sar_cnt <= 13'd1;
                                if (wdata_i[3] && !cpu_sleep_i) begin
                                    sar_sample_en_o <= 1'b0;
                                    sar_state       <= SAR_WAIT_SLEEP;
                                end else begin
                                    sar_sample_en_o <= 1'b1;
                                    sar_state       <= SAR_SAMPLE;
                                end
                            end
                        end

                        6'd1: begin // AFE_STATUS (W1C)
                            if (wdata_i[1]) sar_eoc   <= 1'b0;
                            if (wdata_i[3]) comp_rise <= 1'b0;
                        end

                        6'd3: begin // DAC_DATA
                            dac_data <= wdata_i[9:0];
                        end

                        6'd4: begin // PWM_CTRL
                            pwm_duty <= wdata_i[9:0];
                            pwm_en   <= wdata_i[15];
                        end

                        6'd5: begin // UART_TX
                            if (!uart_tx_busy) begin
                                uart_shift    <= wdata_i[7:0];
                                uart_tx_o     <= 1'b0;
                                uart_bit_cnt  <= 4'd10;
                                uart_baud_cnt <= uart_div;
                            end
                        end

                        6'd6: begin // UART_DIV
                            uart_div <= wdata_i[15:0];
                        end

                        6'd7: begin // GPIO
                            gpio_out_o <= wdata_i[2:0];
                        end

                        6'd9: begin // TIMER_CMP
                            timer_cmp <= wdata_i[23:0];
                            timer_en  <= wdata_i[30];
                            if (wdata_i[31]) begin
                                timer_irq_pending <= 1'b0;
                            end
                        end

                        6'd10: begin // SPI_AUX
                            aux_tx_data_o   <= wdata_i[7:0];
                            aux_cs_hold_o   <= wdata_i[8];
                            aux_req_o       <= 1'b1;
                            aux_busy_shadow <= 1'b1;
                        end

                        default: begin
                            // Read-only or unmapped registers ignore writes
                        end
                    endcase
                end
            end
        end
    end

endmodule
