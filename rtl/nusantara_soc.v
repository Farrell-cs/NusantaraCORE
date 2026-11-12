`include "nusantara_defs.vh"

module nusantara_soc #(
    parameter IMEM_DEPTH      = 4096,
    parameter DMEM_DEPTH      = 4096,
    parameter INIT_FILE       = "",
    parameter ADC_CONV_CYCLES = 8
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [11:0] adc_sample_i,
    output wire [11:0] dac_code_o,
    output wire [3:0]  gpio_o,
    output wire        sleep_o,
    input  wire        irq_ext_i
);

    // Instruction memory bus
    wire        imem_req;
    wire [31:0] imem_addr;
    wire [31:0] imem_rdata;
    wire        imem_rvalid;

    // Data memory bus
    wire        dmem_req;
    wire        dmem_we;
    wire [3:0]  dmem_wstrb;
    wire [31:0] dmem_addr;
    wire [31:0] dmem_wdata;
    wire [31:0] dmem_rdata;
    wire        dmem_rvalid;

    // MMIO bus
    wire        mmio_valid;
    wire        mmio_ready;
    wire        mmio_we;
    wire [3:0]  mmio_wstrb;
    wire [31:0] mmio_addr;
    wire [31:0] mmio_wdata;
    wire [31:0] mmio_rdata;

    // MMIO slave decode: 0x4000_00xx = analog_afe_stub, 0x4000_01xx = timer
    wire        sel_afe;
    wire        sel_timer;
    wire        afe_mmio_valid;
    wire        afe_mmio_ready;
    wire [31:0] afe_mmio_rdata;
    wire        afe_irq;

    assign sel_afe        = (mmio_addr[11:8] == 4'h0);
    assign sel_timer      = (mmio_addr[11:8] == 4'h1);
    assign afe_mmio_valid = mmio_valid && sel_afe;

    // Simple 32-bit timer/prescaler at 0x4000_0100 (disabled on reset)
    // 0x4000_0100 TIMER_CTRL: bit 0 = EN, bit 1 = IRQ_PENDING (W1C)
    // 0x4000_0104 TIMER_CMP:  32-bit compare period
    // 0x4000_0108 TIMER_CNT:  32-bit counter (RO)
    reg        timer_en;
    reg        timer_irq;
    reg [31:0] timer_cmp;
    reg [31:0] timer_cnt;
    reg [31:0] timer_mmio_rdata;

    wire       timer_wr;
    wire [5:0] timer_offset;

    assign timer_offset = mmio_addr[7:2];
    assign timer_wr     = mmio_valid && sel_timer && mmio_we;

    always @(posedge clk) begin
        if (!rst_n) begin
            timer_en  <= 1'b0;
            timer_irq <= 1'b0;
            timer_cmp <= 32'hFFFF_FFFF;
            timer_cnt <= 32'd0;
        end else begin
            if (timer_en) begin
                if (timer_cnt >= timer_cmp) begin
                    timer_cnt <= 32'd0;
                    timer_irq <= 1'b1;
                end else begin
                    timer_cnt <= timer_cnt + 32'd1;
                end
            end else begin
                timer_cnt <= 32'd0;
            end

            if (timer_wr) begin
                case (timer_offset)
                    6'h00: begin
                        if (mmio_wstrb[0]) begin
                            timer_en <= mmio_wdata[0];
                            if (mmio_wdata[1]) begin
                                timer_irq <= 1'b0;
                            end
                        end
                    end
                    6'h01: begin
                        if (mmio_wstrb[0]) timer_cmp[7:0]   <= mmio_wdata[7:0];
                        if (mmio_wstrb[1]) timer_cmp[15:8]  <= mmio_wdata[15:8];
                        if (mmio_wstrb[2]) timer_cmp[23:16] <= mmio_wdata[23:16];
                        if (mmio_wstrb[3]) timer_cmp[31:24] <= mmio_wdata[31:24];
                    end
                    default: begin
                    end
                endcase
            end
        end
    end

    always @(*) begin
        case (timer_offset)
            6'h00:   timer_mmio_rdata = {30'd0, timer_irq, timer_en};
            6'h01:   timer_mmio_rdata = timer_cmp;
            6'h02:   timer_mmio_rdata = timer_cnt;
            default: timer_mmio_rdata = 32'd0;
        endcase
    end

    assign mmio_ready = sel_afe ? afe_mmio_ready : 1'b1;
    assign mmio_rdata = sel_afe   ? afe_mmio_rdata   :
                        sel_timer ? timer_mmio_rdata : 32'd0;

    // Combined external interrupt (external pin OR analog AFE EOC IRQ)
    wire core_irq_ext;
    assign core_irq_ext = irq_ext_i || afe_irq;

    nusantara_core #(
        .RESET_VECTOR(`MEM_IMEM_BASE)
    ) u_core (
        .clk           (clk),
        .rst_n         (rst_n),
        .imem_req_o    (imem_req),
        .imem_addr_o   (imem_addr),
        .imem_rdata_i  (imem_rdata),
        .imem_rvalid_i (imem_rvalid),
        .dmem_req_o    (dmem_req),
        .dmem_we_o     (dmem_we),
        .dmem_wstrb_o  (dmem_wstrb),
        .dmem_addr_o   (dmem_addr),
        .dmem_wdata_o  (dmem_wdata),
        .dmem_rdata_i  (dmem_rdata),
        .dmem_rvalid_i (dmem_rvalid),
        .mmio_valid_o  (mmio_valid),
        .mmio_ready_i  (mmio_ready),
        .mmio_we_o     (mmio_we),
        .mmio_wstrb_o  (mmio_wstrb),
        .mmio_addr_o   (mmio_addr),
        .mmio_wdata_o  (mmio_wdata),
        .mmio_rdata_i  (mmio_rdata),
        .irq_ext_i     (core_irq_ext),
        .irq_timer_i   (timer_irq),
        .sleep_o       (sleep_o)
    );

    imem_sram #(
        .DEPTH     (IMEM_DEPTH),
        .INIT_FILE (INIT_FILE)
    ) u_imem (
        .clk      (clk),
        .rst_n    (rst_n),
        .req_i    (imem_req),
        .addr_i   (imem_addr),
        .rdata_o  (imem_rdata),
        .rvalid_o (imem_rvalid)
    );

    dmem_sram #(
        .DEPTH(DMEM_DEPTH)
    ) u_dmem (
        .clk      (clk),
        .rst_n    (rst_n),
        .req_i    (dmem_req),
        .we_i     (dmem_we),
        .wstrb_i  (dmem_wstrb),
        .addr_i   (dmem_addr),
        .wdata_i  (dmem_wdata),
        .rdata_o  (dmem_rdata),
        .rvalid_o (dmem_rvalid)
    );

    analog_afe_stub #(
        .ADC_CONV_CYCLES(ADC_CONV_CYCLES)
    ) u_afe (
        .clk          (clk),
        .rst_n        (rst_n),
        .mmio_valid_i (afe_mmio_valid),
        .mmio_ready_o (afe_mmio_ready),
        .mmio_we_i    (mmio_we),
        .mmio_wstrb_i (mmio_wstrb),
        .mmio_addr_i  (mmio_addr),
        .mmio_wdata_i (mmio_wdata),
        .mmio_rdata_o (afe_mmio_rdata),
        .adc_sample_i (adc_sample_i),
        .dac_code_o   (dac_code_o),
        .gpio_o       (gpio_o),
        .irq_o        (afe_irq)
    );

endmodule
