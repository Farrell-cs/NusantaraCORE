`default_nettype none

module tt_um_nusantara_core (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);

    // Core unified memory bus
    wire        mem_valid;
    wire        mem_instr;
    wire        mem_we;
    wire [3:0]  mem_wstrb;
    wire [31:0] mem_addr;
    wire [31:0] mem_wdata;
    wire [31:0] mem_rdata;
    wire        mem_ready;

    // Address decode: 0x4xxx_xxxx -> analog/digital peripherals, else -> QSPI memory
    wire        sel_periph;
    wire        qspi_req;
    wire        periph_req;
    wire [31:0] qspi_rdata;
    wire        qspi_ready;
    wire [31:0] periph_rdata;
    wire        periph_ready;

    assign sel_periph = (mem_addr[31:28] == 4'h4);
    assign qspi_req   = mem_valid && !sel_periph;
    assign periph_req = mem_valid &&  sel_periph;
    assign mem_ready  = sel_periph ? periph_ready : qspi_ready;
    assign mem_rdata  = sel_periph ? periph_rdata : qspi_rdata;

    // Interrupts and low-noise sleep status
    wire irq_adc;
    wire irq_ext;
    wire irq_timer;
    wire cpu_sleep;

    // Auxiliary SPI bridge (tt_analog_periph -> tt_qspi_ctrl uio[7])
    wire       aux_req;
    wire       aux_cs_hold;
    wire [7:0] aux_tx_data;
    wire [7:0] aux_rx_data;
    wire       aux_done;
    wire       aux_busy;

    // Peripheral outputs mapped to uo_out
    wire       uart_tx;
    wire       dac_pdm;
    wire       pwm_out;
    wire       sar_sample_en;
    wire [2:0] gpio_out;

    assign uo_out = {cpu_sleep, gpio_out, sar_sample_en, pwm_out, dac_pdm, uart_tx};

    // RV32EM + Zicsr CPU Core
    tt_core_rv32em #(
        .RESET_VECTOR(32'h0000_0000)
    ) u_core (
        .clk         (clk),
        .rst_n       (rst_n),
        .mem_valid_o (mem_valid),
        .mem_instr_o (mem_instr),
        .mem_we_o    (mem_we),
        .mem_wstrb_o (mem_wstrb),
        .mem_addr_o  (mem_addr),
        .mem_wdata_o (mem_wdata),
        .mem_rdata_i (mem_rdata),
        .mem_ready_i (mem_ready),
        .irq_adc_i   (irq_adc),
        .irq_ext_i   (irq_ext),
        .irq_timer_i (irq_timer),
        .sleep_o     (cpu_sleep)
    );

    // Tiny Tapeout QSPI Pmod + Single-SPI Fallback + Aux SPI Controller
    tt_qspi_ctrl u_qspi (
        .clk           (clk),
        .rst_n         (rst_n),
        .req_i         (qspi_req),
        .we_i          (mem_we),
        .wstrb_i       (mem_wstrb),
        .addr_i        (mem_addr),
        .wdata_i       (mem_wdata),
        .rdata_o       (qspi_rdata),
        .ready_o       (qspi_ready),
        .aux_req_i     (aux_req),
        .aux_cs_hold_i (aux_cs_hold),
        .aux_tx_data_i (aux_tx_data),
        .aux_rx_data_o (aux_rx_data),
        .aux_done_o    (aux_done),
        .aux_busy_o    (aux_busy),
        .boot_qspi_i   (ui_in[0]),
        .uio_in_i      (uio_in),
        .uio_out_o     (uio_out),
        .uio_oe_o      (uio_oe)
    );

    // Mixed-Signal Analog Testing Peripheral Suite (0x4000_0000)
    tt_analog_periph u_periph (
        .clk             (clk),
        .rst_n           (rst_n),
        .req_i           (periph_req),
        .we_i            (mem_we),
        .wstrb_i         (mem_wstrb),
        .addr_i          (mem_addr[7:0]),
        .wdata_i         (mem_wdata),
        .rdata_o         (periph_rdata),
        .ready_o         (periph_ready),
        .comp_in_i       (ui_in[1]),
        .irq_ext_in_i    (ui_in[2]),
        .uart_rx_i       (ui_in[3]),
        .gpio_in_i       (ui_in[7:4]),
        .cpu_sleep_i     (cpu_sleep),
        .uart_tx_o       (uart_tx),
        .dac_pdm_o       (dac_pdm),
        .pwm_out_o       (pwm_out),
        .sar_sample_en_o (sar_sample_en),
        .gpio_out_o      (gpio_out),
        .irq_adc_o       (irq_adc),
        .irq_ext_o       (irq_ext),
        .irq_timer_o     (irq_timer),
        .aux_req_o       (aux_req),
        .aux_cs_hold_o   (aux_cs_hold),
        .aux_tx_data_o   (aux_tx_data),
        .aux_rx_data_i   (aux_rx_data),
        .aux_done_i      (aux_done),
        .aux_busy_i      (aux_busy)
    );

    // Suppress unused input/bus hints cleanly
    wire _unused = &{1'b0, ena, mem_instr};

endmodule

`default_nettype wire
