module regfile (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [4:0]  rs1_addr_i,
    input  wire [4:0]  rs2_addr_i,
    output wire [31:0] rs1_data_o,
    output wire [31:0] rs2_data_o,
    input  wire        rd_we_i,
    input  wire [4:0]  rd_addr_i,
    input  wire [31:0] rd_wdata_i
);

    reg [31:0] regs [0:31];
    integer i;

    always @(posedge clk) begin
        if (!rst_n) begin
            for (i = 0; i < 32; i = i + 1) begin
                regs[i] <= 32'd0;
            end
        end else if (rd_we_i && (rd_addr_i != 5'd0)) begin
            regs[rd_addr_i] <= rd_wdata_i;
        end
    end

    // Combinational read with x0 hardwired to zero and same-cycle write-to-read bypass
    assign rs1_data_o = (rs1_addr_i == 5'd0) ? 32'd0 :
                        (rd_we_i && (rd_addr_i == rs1_addr_i)) ? rd_wdata_i :
                        regs[rs1_addr_i];

    assign rs2_data_o = (rs2_addr_i == 5'd0) ? 32'd0 :
                        (rd_we_i && (rd_addr_i == rs2_addr_i)) ? rd_wdata_i :
                        regs[rs2_addr_i];

endmodule
