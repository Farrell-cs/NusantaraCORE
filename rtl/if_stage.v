`include "nusantara_defs.vh"

module if_stage #(
    parameter RESET_VECTOR = 32'h0000_0000
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        stall_i,
    input  wire        flush_i,
    input  wire        sleep_i,
    input  wire        redirect_valid_i,
    input  wire [31:0] redirect_pc_i,
    output wire        imem_req_o,
    output wire [31:0] imem_addr_o,
    input  wire [31:0] imem_rdata_i,
    input  wire        imem_rvalid_i,
    output wire        if_id_valid_o,
    output wire [31:0] if_id_pc_o,
    output wire [31:0] if_id_pc_plus4_o,
    output wire [31:0] if_id_instr_o
);

    reg [31:0] fetch_pc;
    reg        req_valid;
    reg [31:0] req_pc;

    // 1-entry hold buffer to preserve returning BRAM instruction across stalls
    reg        hold_valid;
    reg [31:0] hold_pc;
    reg [31:0] hold_instr;

    wire issue_redirect = redirect_valid_i && !sleep_i;
    wire issue_normal   = !redirect_valid_i && !flush_i && !stall_i && !sleep_i;

    assign imem_req_o  = issue_redirect || issue_normal;
    assign imem_addr_o = redirect_valid_i ? redirect_pc_i : fetch_pc;

    assign if_id_valid_o    = hold_valid ? 1'b1       : (req_valid && imem_rvalid_i);
    assign if_id_pc_o       = hold_valid ? hold_pc    : req_pc;
    assign if_id_pc_plus4_o = if_id_pc_o + 32'd4;
    assign if_id_instr_o    = hold_valid ? hold_instr : imem_rdata_i;

    always @(posedge clk) begin
        if (!rst_n) begin
            fetch_pc   <= RESET_VECTOR;
            req_valid  <= 1'b0;
            req_pc     <= RESET_VECTOR;
            hold_valid <= 1'b0;
            hold_pc    <= RESET_VECTOR;
            hold_instr <= `INSTR_NOP;
        end else if (redirect_valid_i) begin
            hold_valid <= 1'b0;
            if (!sleep_i) begin
                req_valid <= 1'b1;
                req_pc    <= redirect_pc_i;
                fetch_pc  <= redirect_pc_i + 32'd4;
            end else begin
                req_valid <= 1'b0;
                fetch_pc  <= redirect_pc_i;
            end
        end else if (flush_i) begin
            hold_valid <= 1'b0;
            req_valid  <= 1'b0;
        end else if (stall_i) begin
            req_valid <= 1'b0;
            if (!hold_valid && req_valid && imem_rvalid_i) begin
                hold_valid <= 1'b1;
                hold_pc    <= req_pc;
                hold_instr <= imem_rdata_i;
            end
        end else begin
            hold_valid <= 1'b0;
            if (!sleep_i) begin
                req_valid <= 1'b1;
                req_pc    <= fetch_pc;
                fetch_pc  <= fetch_pc + 32'd4;
            end else begin
                req_valid <= 1'b0;
            end
        end
    end

endmodule
