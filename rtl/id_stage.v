`include "nusantara_defs.vh"

module id_stage (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        stall_i,
    input  wire        flush_i,
    input  wire        if_id_valid_i,
    input  wire [31:0] if_id_pc_i,
    input  wire [31:0] if_id_pc_plus4_i,
    input  wire [31:0] if_id_instr_i,
    output wire [4:0]  rs1_addr_o,
    output wire [4:0]  rs2_addr_o,
    input  wire [31:0] rs1_data_i,
    input  wire [31:0] rs2_data_i,
    output reg         id_ex_valid_o,
    output reg  [31:0] id_ex_pc_o,
    output reg  [31:0] id_ex_pc_plus4_o,
    output reg  [31:0] id_ex_instr_o,
    output reg  [31:0] id_ex_rs1_data_o,
    output reg  [31:0] id_ex_rs2_data_o,
    output reg  [31:0] id_ex_imm_o,
    output reg  [4:0]  id_ex_rd_addr_o,
    output reg         id_ex_rd_we_o,
    output reg  [3:0]  id_ex_alu_op_o,
    output reg         id_ex_alu_src_a_pc_o,
    output reg         id_ex_alu_src_b_imm_o,
    output reg         id_ex_is_branch_o,
    output reg         id_ex_is_jal_o,
    output reg         id_ex_is_jalr_o,
    output reg  [2:0]  id_ex_funct3_o,
    output reg         id_ex_is_load_o,
    output reg         id_ex_is_store_o,
    output reg         id_ex_is_mdu_o,
    output reg         id_ex_is_csr_o,
    output reg  [11:0] id_ex_csr_addr_o,
    output reg         id_ex_csr_use_imm_o,
    output reg         id_ex_is_mret_o,
    output reg         id_ex_is_wfi_o,
    output reg         id_ex_is_ecall_o,
    output reg         id_ex_is_ebreak_o,
    output reg         id_ex_illegal_instr_o
);

    wire [6:0]  opcode   = if_id_instr_i[6:0];
    wire [4:0]  rd       = if_id_instr_i[11:7];
    wire [2:0]  funct3   = if_id_instr_i[14:12];
    wire [4:0]  rs1      = if_id_instr_i[19:15];
    wire [4:0]  rs2      = if_id_instr_i[24:20];
    wire [6:0]  funct7   = if_id_instr_i[31:25];
    wire [11:0] csr_addr = if_id_instr_i[31:20];

    wire [31:0] imm_i   = {{20{if_id_instr_i[31]}}, if_id_instr_i[31:20]};
    wire [31:0] imm_s   = {{20{if_id_instr_i[31]}}, if_id_instr_i[31:25], if_id_instr_i[11:7]};
    wire [31:0] imm_b   = {{19{if_id_instr_i[31]}}, if_id_instr_i[31], if_id_instr_i[7],
                           if_id_instr_i[30:25], if_id_instr_i[11:8], 1'b0};
    wire [31:0] imm_u   = {if_id_instr_i[31:12], 12'd0};
    wire [31:0] imm_j   = {{11{if_id_instr_i[31]}}, if_id_instr_i[31], if_id_instr_i[19:12],
                           if_id_instr_i[20], if_id_instr_i[30:21], 1'b0};
    wire [31:0] imm_csr = {27'd0, if_id_instr_i[19:15]};

    assign rs1_addr_o = rs1;
    assign rs2_addr_o = rs2;

    reg [31:0] dec_imm;
    reg        dec_rd_we;
    reg [3:0]  dec_alu_op;
    reg        dec_alu_src_a_pc;
    reg        dec_alu_src_b_imm;
    reg        dec_is_branch;
    reg        dec_is_jal;
    reg        dec_is_jalr;
    reg        dec_is_load;
    reg        dec_is_store;
    reg        dec_is_mdu;
    reg        dec_is_csr;
    reg        dec_csr_use_imm;
    reg        dec_is_mret;
    reg        dec_is_wfi;
    reg        dec_is_ecall;
    reg        dec_is_ebreak;
    reg        dec_illegal_instr;

    always @(*) begin
        dec_imm           = 32'd0;
        dec_rd_we         = 1'b0;
        dec_alu_op        = `ALU_ADD;
        dec_alu_src_a_pc  = 1'b0;
        dec_alu_src_b_imm = 1'b0;
        dec_is_branch     = 1'b0;
        dec_is_jal        = 1'b0;
        dec_is_jalr       = 1'b0;
        dec_is_load       = 1'b0;
        dec_is_store      = 1'b0;
        dec_is_mdu        = 1'b0;
        dec_is_csr        = 1'b0;
        dec_csr_use_imm   = 1'b0;
        dec_is_mret       = 1'b0;
        dec_is_wfi        = 1'b0;
        dec_is_ecall      = 1'b0;
        dec_is_ebreak     = 1'b0;
        dec_illegal_instr = 1'b0;

        case (opcode)
            `OP_LUI: begin
                dec_imm           = imm_u;
                dec_rd_we         = (rd != 5'd0);
                dec_alu_op        = `ALU_PASS_B;
                dec_alu_src_b_imm = 1'b1;
            end

            `OP_AUIPC: begin
                dec_imm           = imm_u;
                dec_rd_we         = (rd != 5'd0);
                dec_alu_op        = `ALU_ADD;
                dec_alu_src_a_pc  = 1'b1;
                dec_alu_src_b_imm = 1'b1;
            end

            `OP_JAL: begin
                dec_imm           = imm_j;
                dec_rd_we         = (rd != 5'd0);
                dec_alu_op        = `ALU_ADD;
                dec_alu_src_a_pc  = 1'b1;
                dec_alu_src_b_imm = 1'b1;
                dec_is_jal        = 1'b1;
            end

            `OP_JALR: begin
                if (funct3 == 3'b000) begin
                    dec_imm           = imm_i;
                    dec_rd_we         = (rd != 5'd0);
                    dec_alu_op        = `ALU_ADD;
                    dec_alu_src_b_imm = 1'b1;
                    dec_is_jalr       = 1'b1;
                end else begin
                    dec_illegal_instr = 1'b1;
                end
            end

            `OP_BRANCH: begin
                case (funct3)
                    3'b000, 3'b001, 3'b100, 3'b101, 3'b110, 3'b111: begin
                        dec_imm           = imm_b;
                        dec_alu_op        = `ALU_ADD;
                        dec_alu_src_a_pc  = 1'b1;
                        dec_alu_src_b_imm = 1'b1;
                        dec_is_branch     = 1'b1;
                    end
                    default: begin
                        dec_illegal_instr = 1'b1;
                    end
                endcase
            end

            `OP_LOAD: begin
                case (funct3)
                    3'b000, 3'b001, 3'b010, 3'b100, 3'b101: begin
                        dec_imm           = imm_i;
                        dec_rd_we         = (rd != 5'd0);
                        dec_alu_op        = `ALU_ADD;
                        dec_alu_src_b_imm = 1'b1;
                        dec_is_load       = 1'b1;
                    end
                    default: begin
                        dec_illegal_instr = 1'b1;
                    end
                endcase
            end

            `OP_STORE: begin
                case (funct3)
                    3'b000, 3'b001, 3'b010: begin
                        dec_imm           = imm_s;
                        dec_alu_op        = `ALU_ADD;
                        dec_alu_src_b_imm = 1'b1;
                        dec_is_store      = 1'b1;
                    end
                    default: begin
                        dec_illegal_instr = 1'b1;
                    end
                endcase
            end

            `OP_IMM: begin
                dec_imm           = imm_i;
                dec_alu_src_b_imm = 1'b1;
                case (funct3)
                    3'b000: begin
                        dec_alu_op = `ALU_ADD;
                        dec_rd_we  = (rd != 5'd0);
                    end
                    3'b010: begin
                        dec_alu_op = `ALU_SLT;
                        dec_rd_we  = (rd != 5'd0);
                    end
                    3'b011: begin
                        dec_alu_op = `ALU_SLTU;
                        dec_rd_we  = (rd != 5'd0);
                    end
                    3'b100: begin
                        dec_alu_op = `ALU_XOR;
                        dec_rd_we  = (rd != 5'd0);
                    end
                    3'b110: begin
                        dec_alu_op = `ALU_OR;
                        dec_rd_we  = (rd != 5'd0);
                    end
                    3'b111: begin
                        dec_alu_op = `ALU_AND;
                        dec_rd_we  = (rd != 5'd0);
                    end
                    3'b001: begin
                        if (funct7 == 7'b0000000) begin
                            dec_alu_op = `ALU_SLL;
                            dec_rd_we  = (rd != 5'd0);
                        end else begin
                            dec_illegal_instr = 1'b1;
                        end
                    end
                    3'b101: begin
                        if (funct7 == 7'b0000000) begin
                            dec_alu_op = `ALU_SRL;
                            dec_rd_we  = (rd != 5'd0);
                        end else if (funct7 == 7'b0100000) begin
                            dec_alu_op = `ALU_SRA;
                            dec_rd_we  = (rd != 5'd0);
                        end else begin
                            dec_illegal_instr = 1'b1;
                        end
                    end
                    default: begin
                        dec_illegal_instr = 1'b1;
                    end
                endcase
            end

            `OP_REG: begin
                if (funct7 == 7'b0000001) begin
                    dec_is_mdu = 1'b1;
                    dec_rd_we  = (rd != 5'd0);
                end else if (funct7 == 7'b0000000) begin
                    dec_rd_we = (rd != 5'd0);
                    case (funct3)
                        3'b000: dec_alu_op = `ALU_ADD;
                        3'b001: dec_alu_op = `ALU_SLL;
                        3'b010: dec_alu_op = `ALU_SLT;
                        3'b011: dec_alu_op = `ALU_SLTU;
                        3'b100: dec_alu_op = `ALU_XOR;
                        3'b101: dec_alu_op = `ALU_SRL;
                        3'b110: dec_alu_op = `ALU_OR;
                        3'b111: dec_alu_op = `ALU_AND;
                        default: dec_illegal_instr = 1'b1;
                    endcase
                end else if (funct7 == 7'b0100000) begin
                    case (funct3)
                        3'b000: begin
                            dec_alu_op = `ALU_SUB;
                            dec_rd_we  = (rd != 5'd0);
                        end
                        3'b101: begin
                            dec_alu_op = `ALU_SRA;
                            dec_rd_we  = (rd != 5'd0);
                        end
                        default: begin
                            dec_illegal_instr = 1'b1;
                        end
                    endcase
                end else begin
                    dec_illegal_instr = 1'b1;
                end
            end

            `OP_FENCE: begin
                if ((funct3 != 3'b000) && (funct3 != 3'b001)) begin
                    dec_illegal_instr = 1'b1;
                end
            end

            `OP_SYSTEM: begin
                case (funct3)
                    3'b000: begin
                        if (if_id_instr_i == 32'h0000_0073) begin
                            dec_is_ecall = 1'b1;
                        end else if (if_id_instr_i == 32'h0010_0073) begin
                            dec_is_ebreak = 1'b1;
                        end else if (if_id_instr_i == 32'h3020_0073) begin
                            dec_is_mret = 1'b1;
                        end else if (if_id_instr_i == 32'h1050_0073) begin
                            dec_is_wfi = 1'b1;
                        end else begin
                            dec_illegal_instr = 1'b1;
                        end
                    end
                    3'b001, 3'b010, 3'b011: begin
                        dec_is_csr      = 1'b1;
                        dec_csr_use_imm = 1'b0;
                        dec_rd_we       = (rd != 5'd0);
                    end
                    3'b101, 3'b110, 3'b111: begin
                        dec_is_csr      = 1'b1;
                        dec_csr_use_imm = 1'b1;
                        dec_imm         = imm_csr;
                        dec_rd_we       = (rd != 5'd0);
                    end
                    default: begin
                        dec_illegal_instr = 1'b1;
                    end
                endcase
            end

            default: begin
                dec_illegal_instr = 1'b1;
            end
        endcase
    end

    always @(posedge clk) begin
        if (!rst_n || flush_i) begin
            id_ex_valid_o         <= 1'b0;
            id_ex_pc_o            <= 32'd0;
            id_ex_pc_plus4_o      <= 32'd0;
            id_ex_instr_o         <= `INSTR_NOP;
            id_ex_rs1_data_o      <= 32'd0;
            id_ex_rs2_data_o      <= 32'd0;
            id_ex_imm_o           <= 32'd0;
            id_ex_rd_addr_o       <= 5'd0;
            id_ex_rd_we_o         <= 1'b0;
            id_ex_alu_op_o        <= `ALU_ADD;
            id_ex_alu_src_a_pc_o  <= 1'b0;
            id_ex_alu_src_b_imm_o <= 1'b0;
            id_ex_is_branch_o     <= 1'b0;
            id_ex_is_jal_o        <= 1'b0;
            id_ex_is_jalr_o       <= 1'b0;
            id_ex_funct3_o        <= 3'd0;
            id_ex_is_load_o       <= 1'b0;
            id_ex_is_store_o      <= 1'b0;
            id_ex_is_mdu_o        <= 1'b0;
            id_ex_is_csr_o        <= 1'b0;
            id_ex_csr_addr_o      <= 12'd0;
            id_ex_csr_use_imm_o   <= 1'b0;
            id_ex_is_mret_o       <= 1'b0;
            id_ex_is_wfi_o        <= 1'b0;
            id_ex_is_ecall_o      <= 1'b0;
            id_ex_is_ebreak_o     <= 1'b0;
            id_ex_illegal_instr_o <= 1'b0;
        end else if (!stall_i) begin
            id_ex_valid_o         <= if_id_valid_i;
            id_ex_pc_o            <= if_id_pc_i;
            id_ex_pc_plus4_o      <= if_id_pc_plus4_i;
            id_ex_instr_o         <= if_id_valid_i ? if_id_instr_i : `INSTR_NOP;
            id_ex_rs1_data_o      <= rs1_data_i;
            id_ex_rs2_data_o      <= rs2_data_i;
            id_ex_imm_o           <= dec_imm;
            id_ex_rd_addr_o       <= rd;
            id_ex_rd_we_o         <= if_id_valid_i && dec_rd_we;
            id_ex_alu_op_o        <= dec_alu_op;
            id_ex_alu_src_a_pc_o  <= dec_alu_src_a_pc;
            id_ex_alu_src_b_imm_o <= dec_alu_src_b_imm;
            id_ex_is_branch_o     <= if_id_valid_i && dec_is_branch;
            id_ex_is_jal_o        <= if_id_valid_i && dec_is_jal;
            id_ex_is_jalr_o       <= if_id_valid_i && dec_is_jalr;
            id_ex_funct3_o        <= funct3;
            id_ex_is_load_o       <= if_id_valid_i && dec_is_load;
            id_ex_is_store_o      <= if_id_valid_i && dec_is_store;
            id_ex_is_mdu_o        <= if_id_valid_i && dec_is_mdu;
            id_ex_is_csr_o        <= if_id_valid_i && dec_is_csr;
            id_ex_csr_addr_o      <= csr_addr;
            id_ex_csr_use_imm_o   <= dec_csr_use_imm;
            id_ex_is_mret_o       <= if_id_valid_i && dec_is_mret;
            id_ex_is_wfi_o        <= if_id_valid_i && dec_is_wfi;
            id_ex_is_ecall_o      <= if_id_valid_i && dec_is_ecall;
            id_ex_is_ebreak_o     <= if_id_valid_i && dec_is_ebreak;
            id_ex_illegal_instr_o <= if_id_valid_i && dec_illegal_instr;
        end
    end

endmodule
