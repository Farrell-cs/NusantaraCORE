`include "nusantara_defs.vh"

module csr_unit (
    input             clk,
    input             rst_n,
    input             csr_en_i,
    input  [2:0]      csr_op_i,
    input  [11:0]     csr_addr_i,
    input  [31:0]     csr_wdata_i,
    output reg [31:0] csr_rdata_o,
    output            csr_illegal_o,
    input             instr_retire_i,
    input             exc_valid_i,
    input  [31:0]     exc_cause_i,
    input  [31:0]     exc_pc_i,
    input  [31:0]     exc_tval_i,
    input             mret_i,
    input             wfi_i,
    input             irq_ext_i,
    input             irq_timer_i,
    output            trap_taken_o,
    output [31:0]     trap_vector_o,
    output [31:0]     mepc_o,
    output            irq_pending_o,
    output            sleep_o
);

    reg        mstatus_mie;
    reg        mstatus_mpie;
    reg        mie_mtie;
    reg        mie_meie;
    reg [31:0] mtvec;
    reg [31:0] mscratch;
    reg [31:0] mepc;
    reg [31:0] mcause;
    reg [31:0] mtval;
    reg [31:0] mcycle;
    reg [31:0] minstret;
    reg        sleep_reg;

    wire [31:0] mstatus_val = {19'd0, 2'b11, 3'd0, mstatus_mpie, 3'd0, mstatus_mie, 3'd0};
    wire [31:0] mie_val     = {20'd0, mie_meie, 3'd0, mie_mtie, 7'd0};
    wire [31:0] mip_val     = {20'd0, irq_ext_i, 3'd0, irq_timer_i, 7'd0};

    // Interrupt status and trap detection
    wire irq_ext_pend   = irq_ext_i && mie_meie;
    wire irq_timer_pend = irq_timer_i && mie_mtie;
    wire irq_taken      = irq_pending_o && mstatus_mie;

    assign irq_pending_o = irq_ext_pend || irq_timer_pend;
    assign trap_taken_o  = exc_valid_i || irq_taken;
    assign trap_vector_o = {mtvec[31:2], 2'b00};
    assign mepc_o        = {mepc[31:2], 2'b00};
    assign sleep_o       = sleep_reg && !irq_pending_o;

    // CSR read and address validity
    reg csr_addr_valid;

    always @(*) begin
        csr_rdata_o    = 32'd0;
        csr_addr_valid = 1'b1;
        case (csr_addr_i)
            `CSR_MSTATUS:  csr_rdata_o = mstatus_val;
            `CSR_MIE:      csr_rdata_o = mie_val;
            `CSR_MTVEC:    csr_rdata_o = {mtvec[31:2], 2'b00};
            `CSR_MSCRATCH: csr_rdata_o = mscratch;
            `CSR_MEPC:     csr_rdata_o = {mepc[31:2], 2'b00};
            `CSR_MCAUSE:   csr_rdata_o = mcause;
            `CSR_MTVAL:    csr_rdata_o = mtval;
            `CSR_MIP:      csr_rdata_o = mip_val;
            `CSR_MCYCLE:   csr_rdata_o = mcycle;
            `CSR_MINSTRET: csr_rdata_o = minstret;
            default: begin
                csr_rdata_o    = 32'd0;
                csr_addr_valid = 1'b0;
            end
        endcase
    end

    // CSR operation decode and write value
    wire csr_op_valid  = (csr_op_i[1:0] != 2'b00);
    wire csr_write_req = (csr_op_i[1:0] == 2'b01) || (csr_wdata_i != 32'd0);
    wire csr_addr_ro   = (csr_addr_i[11:10] == 2'b11);

    assign csr_illegal_o = csr_en_i && (!csr_addr_valid || !csr_op_valid || (csr_addr_ro && csr_write_req));

    reg [31:0] csr_new_val;

    always @(*) begin
        case (csr_op_i[1:0])
            2'b01:   csr_new_val = csr_wdata_i;
            2'b10:   csr_new_val = csr_rdata_o | csr_wdata_i;
            2'b11:   csr_new_val = csr_rdata_o & ~csr_wdata_i;
            default: csr_new_val = csr_rdata_o;
        endcase
    end

    wire csr_do_write = csr_en_i && !csr_illegal_o && csr_write_req;

    always @(posedge clk) begin
        if (!rst_n) begin
            mstatus_mie  <= 1'b0;
            mstatus_mpie <= 1'b0;
            mie_mtie     <= 1'b0;
            mie_meie     <= 1'b0;
            mtvec        <= 32'd0;
            mscratch     <= 32'd0;
            mepc         <= 32'd0;
            mcause       <= 32'd0;
            mtval        <= 32'd0;
            mcycle       <= 32'd0;
            minstret     <= 32'd0;
            sleep_reg    <= 1'b0;
        end else begin
            // Performance counters
            mcycle <= mcycle + 32'd1;
            if (instr_retire_i) begin
                minstret <= minstret + 32'd1;
            end

            // WFI sleep control
            if (irq_pending_o || trap_taken_o) begin
                sleep_reg <= 1'b0;
            end else if (wfi_i) begin
                sleep_reg <= 1'b1;
            end

            // Trap entry, MRET return, and CSR writes
            if (exc_valid_i) begin
                mepc         <= {exc_pc_i[31:2], 2'b00};
                mcause       <= exc_cause_i;
                mtval        <= exc_tval_i;
                mstatus_mpie <= mstatus_mie;
                mstatus_mie  <= 1'b0;
            end else if (irq_taken) begin
                mepc         <= {exc_pc_i[31:2], 2'b00};
                mcause       <= irq_ext_pend ? `CAUSE_IRQ_EXT : `CAUSE_IRQ_TIMER;
                mtval        <= 32'd0;
                mstatus_mpie <= mstatus_mie;
                mstatus_mie  <= 1'b0;
            end else if (mret_i) begin
                mstatus_mie  <= mstatus_mpie;
                mstatus_mpie <= 1'b1;
            end else if (csr_do_write) begin
                case (csr_addr_i)
                    `CSR_MSTATUS: begin
                        mstatus_mie  <= csr_new_val[3];
                        mstatus_mpie <= csr_new_val[7];
                    end
                    `CSR_MIE: begin
                        mie_mtie <= csr_new_val[7];
                        mie_meie <= csr_new_val[11];
                    end
                    `CSR_MTVEC:    mtvec    <= {csr_new_val[31:2], 2'b00};
                    `CSR_MSCRATCH: mscratch <= csr_new_val;
                    `CSR_MEPC:     mepc     <= {csr_new_val[31:2], 2'b00};
                    `CSR_MCAUSE:   mcause   <= csr_new_val;
                    `CSR_MTVAL:    mtval    <= csr_new_val;
                    `CSR_MCYCLE:   mcycle   <= csr_new_val;
                    `CSR_MINSTRET: minstret <= csr_new_val;
                    default: begin
                        // MIP is read-only reflection of IRQ inputs
                    end
                endcase
            end
        end
    end

endmodule
