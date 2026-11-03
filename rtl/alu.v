`include "nusantara_defs.vh"

module alu (
    input  [3:0]      alu_op_i,
    input  [31:0]     op_a_i,
    input  [31:0]     op_b_i,
    input  [2:0]      funct3_i,
    input  [31:0]     rs1_i,
    input  [31:0]     rs2_i,
    output reg [31:0] result_o,
    output reg        branch_taken_o
);

    wire signed [31:0] op_a_signed;
    wire signed [31:0] op_b_signed;
    wire signed [31:0] sra_result;
    wire signed [31:0] rs1_signed;
    wire signed [31:0] rs2_signed;

    assign op_a_signed = op_a_i;
    assign op_b_signed = op_b_i;
    assign sra_result  = op_a_signed >>> op_b_i[4:0];
    assign rs1_signed  = rs1_i;
    assign rs2_signed  = rs2_i;

    always @(*) begin
        result_o = 32'd0;
        case (alu_op_i)
            `ALU_ADD:    result_o = op_a_i + op_b_i;
            `ALU_SUB:    result_o = op_a_i - op_b_i;
            `ALU_SLL:    result_o = op_a_i << op_b_i[4:0];
            `ALU_SLT:    result_o = (op_a_signed < op_b_signed) ? 32'd1 : 32'd0;
            `ALU_SLTU:   result_o = (op_a_i < op_b_i) ? 32'd1 : 32'd0;
            `ALU_XOR:    result_o = op_a_i ^ op_b_i;
            `ALU_SRL:    result_o = op_a_i >> op_b_i[4:0];
            `ALU_SRA:    result_o = sra_result;
            `ALU_OR:     result_o = op_a_i | op_b_i;
            `ALU_AND:    result_o = op_a_i & op_b_i;
            `ALU_PASS_B: result_o = op_b_i;
            default:     result_o = 32'd0;
        endcase
    end

    always @(*) begin
        branch_taken_o = 1'b0;
        case (funct3_i)
            3'b000:  branch_taken_o = (rs1_i == rs2_i);
            3'b001:  branch_taken_o = (rs1_i != rs2_i);
            3'b100:  branch_taken_o = (rs1_signed < rs2_signed);
            3'b101:  branch_taken_o = (rs1_signed >= rs2_signed);
            3'b110:  branch_taken_o = (rs1_i < rs2_i);
            3'b111:  branch_taken_o = (rs1_i >= rs2_i);
            default: branch_taken_o = 1'b0;
        endcase
    end

endmodule
