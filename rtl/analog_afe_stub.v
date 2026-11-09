module analog_afe_stub #(
    parameter ADC_CONV_CYCLES = 8
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        mmio_valid_i,
    output wire        mmio_ready_o,
    input  wire        mmio_we_i,
    input  wire [3:0]  mmio_wstrb_i,
    input  wire [31:0] mmio_addr_i,
    input  wire [31:0] mmio_wdata_i,
    output reg  [31:0] mmio_rdata_o,
    input  wire [11:0] adc_sample_i,
    output wire [11:0] dac_code_o,
    output wire [3:0]  gpio_o,
    output wire        irq_o
);

    localparam [5:0] REG_CTRL        = 6'h00; // 0x00
    localparam [5:0] REG_STATUS      = 6'h01; // 0x04
    localparam [5:0] REG_ADC_DATA    = 6'h02; // 0x08
    localparam [5:0] REG_DAC_DATA    = 6'h03; // 0x0C
    localparam [5:0] REG_COMP_THRESH = 6'h04; // 0x10
    localparam [5:0] REG_GPIO_OUT    = 6'h05; // 0x14

    localparam [7:0] CONV_RELOAD = (ADC_CONV_CYCLES > 1) ? (ADC_CONV_CYCLES - 1) : 8'd0;

    wire [5:0] reg_offset;
    wire       mmio_xfer;
    wire       mmio_wr;
    wire       mmio_rd;

    assign reg_offset   = mmio_addr_i[7:2];
    assign mmio_ready_o = 1'b1;
    assign mmio_xfer    = mmio_valid_i && mmio_ready_o;
    assign mmio_wr      = mmio_xfer && mmio_we_i;
    assign mmio_rd      = mmio_xfer && !mmio_we_i;

    reg        adc_irq_en;
    reg [3:0]  pga_gain;
    reg        comp_en;
    reg        adc_busy;
    reg        adc_eoc;
    reg [7:0]  adc_cnt;
    reg [11:0] adc_data;
    reg [11:0] dac_data;
    reg [11:0] comp_thresh;
    reg [3:0]  gpio_out_reg;

    wire comp_out;
    wire adc_start_req;
    wire eoc_clear_req;

    assign comp_out      = comp_en && (adc_sample_i >= comp_thresh);
    assign adc_start_req = mmio_wr && (reg_offset == REG_CTRL) && mmio_wstrb_i[0] && mmio_wdata_i[0];
    assign eoc_clear_req = (mmio_wr && (reg_offset == REG_STATUS) && mmio_wstrb_i[0] && mmio_wdata_i[1]) ||
                           (mmio_rd && (reg_offset == REG_ADC_DATA));

    assign dac_code_o = dac_data;
    assign gpio_o     = gpio_out_reg;
    assign irq_o      = adc_eoc && adc_irq_en;

    always @(posedge clk) begin
        if (!rst_n) begin
            adc_irq_en   <= 1'b0;
            pga_gain     <= 4'd0;
            comp_en      <= 1'b0;
            adc_busy     <= 1'b0;
            adc_eoc      <= 1'b0;
            adc_cnt      <= 8'd0;
            adc_data     <= 12'd0;
            dac_data     <= 12'd0;
            comp_thresh  <= 12'd0;
            gpio_out_reg <= 4'd0;
        end else begin
            // Clear EOC on W1C or ADC_DATA read
            if (eoc_clear_req) begin
                adc_eoc <= 1'b0;
            end

            // ADC conversion state machine
            if (adc_busy) begin
                if (adc_cnt == 8'd0) begin
                    adc_busy <= 1'b0;
                    adc_data <= adc_sample_i;
                    adc_eoc  <= 1'b1;
                end else begin
                    adc_cnt <= adc_cnt - 8'd1;
                end
            end else if (adc_start_req) begin
                adc_busy <= 1'b1;
                adc_cnt  <= CONV_RELOAD;
            end

            // MMIO register writes
            if (mmio_wr) begin
                case (reg_offset)
                    REG_CTRL: begin
                        if (mmio_wstrb_i[0]) begin
                            adc_irq_en <= mmio_wdata_i[1];
                            pga_gain   <= mmio_wdata_i[7:4];
                        end
                        if (mmio_wstrb_i[1]) begin
                            comp_en    <= mmio_wdata_i[8];
                        end
                    end

                    REG_DAC_DATA: begin
                        if (mmio_wstrb_i[0]) begin
                            dac_data[7:0]  <= mmio_wdata_i[7:0];
                        end
                        if (mmio_wstrb_i[1]) begin
                            dac_data[11:8] <= mmio_wdata_i[11:8];
                        end
                    end

                    REG_COMP_THRESH: begin
                        if (mmio_wstrb_i[0]) begin
                            comp_thresh[7:0]  <= mmio_wdata_i[7:0];
                        end
                        if (mmio_wstrb_i[1]) begin
                            comp_thresh[11:8] <= mmio_wdata_i[11:8];
                        end
                    end

                    REG_GPIO_OUT: begin
                        if (mmio_wstrb_i[0]) begin
                            gpio_out_reg <= mmio_wdata_i[3:0];
                        end
                    end

                    default: begin
                    end
                endcase
            end
        end
    end

    always @(*) begin
        case (reg_offset)
            REG_CTRL:        mmio_rdata_o = {23'd0, comp_en, pga_gain, 2'b00, adc_irq_en, 1'b0};
            REG_STATUS:      mmio_rdata_o = {29'd0, comp_out, adc_eoc, adc_busy};
            REG_ADC_DATA:    mmio_rdata_o = {20'd0, adc_data};
            REG_DAC_DATA:    mmio_rdata_o = {20'd0, dac_data};
            REG_COMP_THRESH: mmio_rdata_o = {20'd0, comp_thresh};
            REG_GPIO_OUT:    mmio_rdata_o = {28'd0, gpio_out_reg};
            default:         mmio_rdata_o = 32'd0;
        endcase
    end

endmodule
