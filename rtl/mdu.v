`include "nusantara_defs.vh"

module mdu (
    input             clk,
    input             rst_n,
    input             start_i,
    input             flush_i,
    input  [2:0]      op_i,
    input  [31:0]     op_a_i,
    input  [31:0]     op_b_i,
    output reg [31:0] result_o,
    output            busy_o,
    output reg        done_o
);

    localparam [1:0] ST_IDLE     = 2'd0;
    localparam [1:0] ST_MUL_EXEC = 2'd1;
    localparam [1:0] ST_DIV_EXEC = 2'd2;
    localparam [1:0] ST_DIV_FIX  = 2'd3;

    reg [1:0] state;

    // Multiplier registers
    reg signed [32:0] mul_a_reg;
    reg signed [32:0] mul_b_reg;
    reg               mul_low_reg;

    // Divider registers
    reg [31:0] div_rem_reg;
    reg [31:0] div_quot_reg;
    reg [31:0] div_divisor_reg;
    reg [4:0]  div_cnt_reg;
    reg        div_quot_neg_reg;
    reg        div_rem_neg_reg;
    reg        div_is_rem_reg;

    // Start-cycle operand decode
    wire is_div_op     = op_i[2];
    wire is_rem_op     = (op_i == `MDU_REM) || (op_i == `MDU_REMU);
    wire is_div_signed = (op_i == `MDU_DIV) || (op_i == `MDU_REM);
    wire div_by_zero   = (op_b_i == 32'd0);
    wire div_overflow  = is_div_signed && (op_a_i == 32'h8000_0000) && (op_b_i == 32'hFFFF_FFFF);

    wire mul_a_signed = (op_i == `MDU_MULH) || (op_i == `MDU_MULHSU);
    wire mul_b_signed = (op_i == `MDU_MULH);
    wire [32:0] mul_a_ext = {mul_a_signed ? op_a_i[31] : 1'b0, op_a_i};
    wire [32:0] mul_b_ext = {mul_b_signed ? op_b_i[31] : 1'b0, op_b_i};

    wire div_a_neg = is_div_signed && op_a_i[31];
    wire div_b_neg = is_div_signed && op_b_i[31];
    wire [31:0] div_a_mag = div_a_neg ? (~op_a_i + 32'd1) : op_a_i;
    wire [31:0] div_b_mag = div_b_neg ? (~op_b_i + 32'd1) : op_b_i;

    // 33x33 signed multiply product
    wire signed [65:0] mul_prod = mul_a_reg * mul_b_reg;

    // Iterative restoring division step
    wire [32:0] div_rem_shift = {div_rem_reg, div_quot_reg[31]};
    wire        div_ge        = (div_rem_shift >= {1'b0, div_divisor_reg});
    wire [32:0] div_diff      = div_rem_shift - {1'b0, div_divisor_reg};
    wire [31:0] div_rem_next  = div_ge ? div_diff[31:0] : div_rem_shift[31:0];
    wire [31:0] div_quot_next = {div_quot_reg[30:0], div_ge};

    // Final signed adjustment for division/remainder
    wire [31:0] div_quot_final = div_quot_neg_reg ? (~div_quot_reg + 32'd1) : div_quot_reg;
    wire [31:0] div_rem_final  = div_rem_neg_reg  ? (~div_rem_reg  + 32'd1) : div_rem_reg;

    assign busy_o = (state != ST_IDLE);

    always @(posedge clk) begin
        if (!rst_n) begin
            state            <= ST_IDLE;
            result_o         <= 32'd0;
            done_o           <= 1'b0;
            mul_a_reg        <= 33'sd0;
            mul_b_reg        <= 33'sd0;
            mul_low_reg      <= 1'b0;
            div_rem_reg      <= 32'd0;
            div_quot_reg     <= 32'd0;
            div_divisor_reg  <= 32'd0;
            div_cnt_reg      <= 5'd0;
            div_quot_neg_reg <= 1'b0;
            div_rem_neg_reg  <= 1'b0;
            div_is_rem_reg   <= 1'b0;
        end else if (flush_i) begin
            state  <= ST_IDLE;
            done_o <= 1'b0;
        end else begin
            done_o <= 1'b0;

            case (state)
                ST_IDLE: begin
                    if (start_i && !done_o) begin
                        if (!is_div_op) begin
                            mul_a_reg   <= $signed(mul_a_ext);
                            mul_b_reg   <= $signed(mul_b_ext);
                            mul_low_reg <= (op_i == `MDU_MUL);
                            state       <= ST_MUL_EXEC;
                        end else if (div_by_zero) begin
                            result_o <= is_rem_op ? op_a_i : 32'hFFFF_FFFF;
                            done_o   <= 1'b1;
                            state    <= ST_IDLE;
                        end else if (div_overflow) begin
                            result_o <= is_rem_op ? 32'h0000_0000 : 32'h8000_0000;
                            done_o   <= 1'b1;
                            state    <= ST_IDLE;
                        end else begin
                            div_rem_reg      <= 32'd0;
                            div_quot_reg     <= div_a_mag;
                            div_divisor_reg  <= div_b_mag;
                            div_cnt_reg      <= 5'd31;
                            div_quot_neg_reg <= div_a_neg ^ div_b_neg;
                            div_rem_neg_reg  <= div_a_neg;
                            div_is_rem_reg   <= is_rem_op;
                            state            <= ST_DIV_EXEC;
                        end
                    end
                end

                ST_MUL_EXEC: begin
                    result_o <= mul_low_reg ? mul_prod[31:0] : mul_prod[63:32];
                    done_o   <= 1'b1;
                    state    <= ST_IDLE;
                end

                ST_DIV_EXEC: begin
                    div_rem_reg  <= div_rem_next;
                    div_quot_reg <= div_quot_next;
                    if (div_cnt_reg == 5'd0) begin
                        state <= ST_DIV_FIX;
                    end else begin
                        div_cnt_reg <= div_cnt_reg - 5'd1;
                    end
                end

                ST_DIV_FIX: begin
                    result_o <= div_is_rem_reg ? div_rem_final : div_quot_final;
                    done_o   <= 1'b1;
                    state    <= ST_IDLE;
                end

                default: begin
                    state <= ST_IDLE;
                end
            endcase
        end
    end

endmodule
