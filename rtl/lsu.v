`include "nusantara_defs.vh"

module lsu (
    input         clk,
    input         rst_n,
    input         req_i,
    input         we_i,
    input  [2:0]  funct3_i,
    input  [31:0] addr_i,
    input  [31:0] wdata_i,
    output reg [31:0] rdata_o,
    output        busy_o,
    output        done_o,
    output        misaligned_o,

    output        dmem_req_o,
    output        dmem_we_o,
    output [3:0]  dmem_wstrb_o,
    output [31:0] dmem_addr_o,
    output [31:0] dmem_wdata_o,
    input  [31:0] dmem_rdata_i,
    input         dmem_rvalid_i,

    output        mmio_valid_o,
    input         mmio_ready_i,
    output        mmio_we_o,
    output [3:0]  mmio_wstrb_o,
    output [31:0] mmio_addr_o,
    output [31:0] mmio_wdata_o,
    input  [31:0] mmio_rdata_i
);

    localparam [1:0] ST_IDLE      = 2'd0;
    localparam [1:0] ST_DMEM_READ = 2'd1;
    localparam [1:0] ST_MMIO_WAIT = 2'd2;

    localparam [31:0] DMEM_BASE_ADDR = `MEM_DMEM_BASE;
    localparam [31:0] MMIO_BASE_ADDR = `MEM_MMIO_BASE;

    reg [1:0]  state;
    reg        done_reg;
    reg [2:0]  funct3_reg;
    reg [1:0]  addr_lo_reg;

    // Registered MMIO transaction outputs
    reg        mmio_we_reg;
    reg [3:0]  mmio_wstrb_reg;
    reg [31:0] mmio_addr_reg;
    reg [31:0] mmio_wdata_reg;

    // Address decode and alignment check
    wire is_dmem = (addr_i[31:28] == DMEM_BASE_ADDR[31:28]);
    wire is_mmio = (addr_i[31:28] == MMIO_BASE_ADDR[31:28]);

    wire half_misaligned = (funct3_i[1:0] == 2'b01) && (addr_i[0] != 1'b0);
    wire word_misaligned = (funct3_i[1:0] == 2'b10) && (addr_i[1:0] != 2'b00);
    wire addr_misaligned = half_misaligned || word_misaligned;

    wire start_valid = (state == ST_IDLE) && !done_reg && req_i && !addr_misaligned;

    assign misaligned_o = (state == ST_IDLE) && !done_reg && req_i && addr_misaligned;

    // Store byte-lane formatting
    reg [3:0]  store_wstrb;
    reg [31:0] store_wdata;

    always @(*) begin
        store_wstrb = 4'b0000;
        store_wdata = 32'd0;
        if (we_i) begin
            case (funct3_i[1:0])
                2'b00: begin
                    case (addr_i[1:0])
                        2'b00: begin
                            store_wstrb = 4'b0001;
                            store_wdata = {24'd0, wdata_i[7:0]};
                        end
                        2'b01: begin
                            store_wstrb = 4'b0010;
                            store_wdata = {16'd0, wdata_i[7:0], 8'd0};
                        end
                        2'b10: begin
                            store_wstrb = 4'b0100;
                            store_wdata = {8'd0, wdata_i[7:0], 16'd0};
                        end
                        default: begin
                            store_wstrb = 4'b1000;
                            store_wdata = {wdata_i[7:0], 24'd0};
                        end
                    endcase
                end
                2'b01: begin
                    if (addr_i[1]) begin
                        store_wstrb = 4'b1100;
                        store_wdata = {wdata_i[15:0], 16'd0};
                    end else begin
                        store_wstrb = 4'b0011;
                        store_wdata = {16'd0, wdata_i[15:0]};
                    end
                end
                2'b10: begin
                    store_wstrb = 4'b1111;
                    store_wdata = wdata_i;
                end
                default: begin
                    store_wstrb = 4'b0000;
                    store_wdata = 32'd0;
                end
            endcase
        end
    end

    // DMEM interface (combinational launch in ST_IDLE for 1-cycle SRAM)
    assign dmem_req_o   = start_valid && is_dmem;
    assign dmem_we_o    = start_valid && is_dmem && we_i;
    assign dmem_wstrb_o = (start_valid && is_dmem && we_i) ? store_wstrb : 4'b0000;
    assign dmem_addr_o  = {addr_i[31:2], 2'b00};
    assign dmem_wdata_o = store_wdata;

    // MMIO interface (registered outputs while in ST_MMIO_WAIT)
    assign mmio_valid_o = (state == ST_MMIO_WAIT);
    assign mmio_we_o    = mmio_we_reg;
    assign mmio_wstrb_o = mmio_wstrb_reg;
    assign mmio_addr_o  = mmio_addr_reg;
    assign mmio_wdata_o = mmio_wdata_reg;

    // Completion and busy status (no combinational dependency on req_i)
    wire dmem_read_done = (state == ST_DMEM_READ) && dmem_rvalid_i;
    wire mmio_done      = (state == ST_MMIO_WAIT) && mmio_ready_i;

    assign done_o = dmem_read_done || mmio_done || done_reg;
    assign busy_o = (state != ST_IDLE) && !done_o;

    // Load byte/halfword lane extraction and sign/zero extension
    wire [31:0] raw_rdata = (state == ST_DMEM_READ) ? dmem_rdata_i :
                            (state == ST_MMIO_WAIT) ? mmio_rdata_i : 32'd0;

    reg [7:0]  sel_byte;
    reg [15:0] sel_half;

    always @(*) begin
        case (addr_lo_reg)
            2'b00:   sel_byte = raw_rdata[7:0];
            2'b01:   sel_byte = raw_rdata[15:8];
            2'b10:   sel_byte = raw_rdata[23:16];
            default: sel_byte = raw_rdata[31:24];
        endcase
    end

    always @(*) begin
        if (addr_lo_reg[1]) begin
            sel_half = raw_rdata[31:16];
        end else begin
            sel_half = raw_rdata[15:0];
        end
    end

    always @(*) begin
        case (funct3_reg)
            3'b000:  rdata_o = {{24{sel_byte[7]}}, sel_byte};
            3'b001:  rdata_o = {{16{sel_half[15]}}, sel_half};
            3'b010:  rdata_o = raw_rdata;
            3'b100:  rdata_o = {24'd0, sel_byte};
            3'b101:  rdata_o = {16'd0, sel_half};
            default: rdata_o = raw_rdata;
        endcase
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            state          <= ST_IDLE;
            done_reg       <= 1'b0;
            funct3_reg     <= 3'd0;
            addr_lo_reg    <= 2'd0;
            mmio_we_reg    <= 1'b0;
            mmio_wstrb_reg <= 4'b0000;
            mmio_addr_reg  <= 32'd0;
            mmio_wdata_reg <= 32'd0;
        end else begin
            done_reg <= 1'b0;

            case (state)
                ST_IDLE: begin
                    if (start_valid) begin
                        funct3_reg  <= funct3_i;
                        addr_lo_reg <= addr_i[1:0];

                        if (is_dmem) begin
                            if (we_i) begin
                                done_reg <= 1'b1;
                                state    <= ST_IDLE;
                            end else begin
                                state    <= ST_DMEM_READ;
                            end
                        end else if (is_mmio) begin
                            mmio_we_reg    <= we_i;
                            mmio_wstrb_reg <= store_wstrb;
                            mmio_addr_reg  <= {addr_i[31:2], 2'b00};
                            mmio_wdata_reg <= store_wdata;
                            state          <= ST_MMIO_WAIT;
                        end else begin
                            // Unmapped access completes cleanly without hanging
                            done_reg <= 1'b1;
                            state    <= ST_IDLE;
                        end
                    end
                end

                ST_DMEM_READ: begin
                    if (dmem_rvalid_i) begin
                        state <= ST_IDLE;
                    end
                end

                ST_MMIO_WAIT: begin
                    if (mmio_ready_i) begin
                        state <= ST_IDLE;
                    end
                end

                default: begin
                    state <= ST_IDLE;
                end
            endcase
        end
    end

endmodule
