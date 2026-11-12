`include "nusantara_defs.vh"

module nusantara_core #(
    parameter RESET_VECTOR = 32'h0000_0000
) (
    input  wire        clk,
    input  wire        rst_n,

    // Instruction memory interface
    output wire        imem_req_o,
    output wire [31:0] imem_addr_o,
    input  wire [31:0] imem_rdata_i,
    input  wire        imem_rvalid_i,

    // Data memory interface
    output wire        dmem_req_o,
    output wire        dmem_we_o,
    output wire [3:0]  dmem_wstrb_o,
    output wire [31:0] dmem_addr_o,
    output wire [31:0] dmem_wdata_o,
    input  wire [31:0] dmem_rdata_i,
    input  wire        dmem_rvalid_i,

    // MMIO peripheral interface
    output wire        mmio_valid_o,
    input  wire        mmio_ready_i,
    output wire        mmio_we_o,
    output wire [3:0]  mmio_wstrb_o,
    output wire [31:0] mmio_addr_o,
    output wire [31:0] mmio_wdata_o,
    input  wire [31:0] mmio_rdata_i,

    // Interrupts and sleep control
    input  wire        irq_ext_i,
    input  wire        irq_timer_i,
    output wire        sleep_o
);

    // IF -> ID signals
    wire        if_id_valid;
    wire [31:0] if_id_pc;
    wire [31:0] if_id_pc_plus4;
    wire [31:0] if_id_instr;

    // Register file connections
    wire [4:0]  rs1_addr;
    wire [4:0]  rs2_addr;
    wire [31:0] rs1_data;
    wire [31:0] rs2_data;
    wire        wb_rd_we;
    wire [4:0]  wb_rd_addr;
    reg  [31:0] wb_rd_wdata;

    // ID -> EX/MEM/WB pipeline registers
    wire        id_ex_valid;
    wire [31:0] id_ex_pc;
    wire [31:0] id_ex_pc_plus4;
    wire [31:0] id_ex_instr;
    wire [31:0] id_ex_rs1_data;
    wire [31:0] id_ex_rs2_data;
    wire [31:0] id_ex_imm;
    wire [4:0]  id_ex_rd_addr;
    wire        id_ex_rd_we;
    wire [3:0]  id_ex_alu_op;
    wire        id_ex_alu_src_a_pc;
    wire        id_ex_alu_src_b_imm;
    wire        id_ex_is_branch;
    wire        id_ex_is_jal;
    wire        id_ex_is_jalr;
    wire [2:0]  id_ex_funct3;
    wire        id_ex_is_load;
    wire        id_ex_is_store;
    wire        id_ex_is_mdu;
    wire        id_ex_is_csr;
    wire [11:0] id_ex_csr_addr;
    wire        id_ex_csr_use_imm;
    wire        id_ex_is_mret;
    wire        id_ex_is_wfi;
    wire        id_ex_is_ecall;
    wire        id_ex_is_ebreak;
    wire        id_ex_illegal_instr;

    // ALU signals
    wire [31:0] alu_op_a;
    wire [31:0] alu_op_b;
    wire [31:0] alu_result;
    wire        alu_branch_taken;

    // MDU signals
    wire        mdu_start;
    wire [31:0] mdu_result;
    wire        mdu_busy;
    wire        mdu_done;

    // LSU signals
    wire        lsu_req;
    wire [31:0] lsu_rdata;
    wire        lsu_busy;
    wire        lsu_done;
    wire        lsu_misaligned_unused;
    wire        lsu_in_flight;

    // CSR and trap signals
    wire        csr_en;
    wire [31:0] csr_wdata;
    wire [31:0] csr_rdata;
    wire        csr_illegal;
    wire        trap_taken;
    wire [31:0] trap_vector;
    wire [31:0] mepc;
    wire        irq_pending;
    wire        csr_sleep;
    wire        csr_irq_ext;
    wire        csr_irq_timer;

    // Branch / jump resolution
    wire [31:0] branch_jump_target;
    wire        branch_jump_taken;

    // Exceptions
    wire        ls_half_misalign;
    wire        ls_word_misalign;
    wire        exc_instr_misalign;
    wire        exc_load_misalign;
    wire        exc_store_misalign;
    wire        exc_illegal;
    wire        exc_ecall;
    wire        exc_ebreak;
    wire        exc_valid;
    reg  [31:0] exc_cause;
    reg  [31:0] exc_tval;
    wire [31:0] exc_pc;

    // Pipeline control
    wire        ex_stall;
    wire        pipe_stall;
    wire        pipe_flush;
    wire        mret_exec;
    wire        wfi_enter;
    wire        branch_jump_exec;
    wire        redirect_valid;
    reg  [31:0] redirect_pc;
    wire        if_sleep;
    wire        instr_retire;

    // Tracks next architectural PC when pipeline is drained (e.g., during WFI sleep)
    reg  [31:0] resume_pc_reg;

    // ALU operand selection
    assign alu_op_a = id_ex_alu_src_a_pc  ? id_ex_pc  : id_ex_rs1_data;
    assign alu_op_b = id_ex_alu_src_b_imm ? id_ex_imm : id_ex_rs2_data;

    // Control-flow targets
    assign branch_jump_target = id_ex_is_jalr ? {alu_result[31:1], 1'b0} : alu_result;
    assign branch_jump_taken  = id_ex_valid && (id_ex_is_jal || id_ex_is_jalr || (id_ex_is_branch && alu_branch_taken));

    // Alignment and synchronous exception detection (independent of trap_taken to avoid loops)
    assign ls_half_misalign   = (id_ex_funct3[1:0] == 2'b01) && (alu_result[0] != 1'b0);
    assign ls_word_misalign   = (id_ex_funct3[1:0] == 2'b10) && (alu_result[1:0] != 2'b00);
    assign exc_load_misalign  = id_ex_valid && id_ex_is_load  && (ls_half_misalign || ls_word_misalign);
    assign exc_store_misalign = id_ex_valid && id_ex_is_store && (ls_half_misalign || ls_word_misalign);
    assign exc_instr_misalign = branch_jump_taken && (branch_jump_target[1:0] != 2'b00);
    assign exc_illegal        = id_ex_valid && (id_ex_illegal_instr || csr_illegal);
    assign exc_ecall          = id_ex_valid && id_ex_is_ecall;
    assign exc_ebreak         = id_ex_valid && id_ex_is_ebreak;

    assign exc_valid = exc_illegal || exc_ecall || exc_ebreak ||
                       exc_instr_misalign || exc_load_misalign || exc_store_misalign;

    always @(*) begin
        if (exc_illegal) begin
            exc_cause = `CAUSE_ILLEGAL_INSTR;
            exc_tval  = id_ex_instr;
        end else if (exc_ecall) begin
            exc_cause = `CAUSE_ECALL_M;
            exc_tval  = 32'd0;
        end else if (exc_ebreak) begin
            exc_cause = `CAUSE_BREAKPOINT;
            exc_tval  = id_ex_pc;
        end else if (exc_instr_misalign) begin
            exc_cause = `CAUSE_INSTR_MISALIGN;
            exc_tval  = branch_jump_target;
        end else if (exc_load_misalign) begin
            exc_cause = `CAUSE_LOAD_MISALIGN;
            exc_tval  = alu_result;
        end else if (exc_store_misalign) begin
            exc_cause = `CAUSE_STORE_MISALIGN;
            exc_tval  = alu_result;
        end else begin
            exc_cause = 32'd0;
            exc_tval  = 32'd0;
        end
    end

    // Precise PC for exceptions and asynchronous interrupts
    assign exc_pc = id_ex_valid ? id_ex_pc :
                    if_id_valid ? if_id_pc : resume_pc_reg;

    // Defer interrupts by 1 cycle if an LSU memory/MMIO transaction is already in flight
    assign lsu_in_flight = lsu_busy || lsu_done;
    assign csr_irq_ext   = irq_ext_i   && !lsu_in_flight;
    assign csr_irq_timer = irq_timer_i && !lsu_in_flight;

    // Functional unit triggers
    assign csr_en    = id_ex_valid && id_ex_is_csr;
    assign csr_wdata = id_ex_csr_use_imm ? id_ex_imm : id_ex_rs1_data;
    assign mdu_start = id_ex_valid && id_ex_is_mdu && !trap_taken && !mdu_busy && !mdu_done;
    assign lsu_req   = id_ex_valid && (id_ex_is_load || id_ex_is_store) && !trap_taken && !lsu_done;

    // Multi-cycle stall and control-flow redirects
    assign ex_stall = id_ex_valid && (
        (id_ex_is_mdu && !mdu_done) ||
        ((id_ex_is_load || id_ex_is_store) && !exc_load_misalign && !exc_store_misalign && !lsu_done)
    );

    assign mret_exec        = id_ex_valid && id_ex_is_mret && !trap_taken;
    assign wfi_enter        = id_ex_valid && id_ex_is_wfi  && !trap_taken && !irq_pending;
    assign branch_jump_exec = branch_jump_taken && !trap_taken;

    assign redirect_valid = trap_taken || mret_exec || wfi_enter || branch_jump_exec;
    assign pipe_flush     = redirect_valid;
    assign pipe_stall     = ex_stall && !trap_taken;
    assign if_sleep       = csr_sleep || wfi_enter;
    assign sleep_o        = csr_sleep;
    assign instr_retire   = id_ex_valid && !ex_stall && !trap_taken;

    always @(*) begin
        if (trap_taken) begin
            redirect_pc = trap_vector;
        end else if (mret_exec) begin
            redirect_pc = mepc;
        end else if (wfi_enter) begin
            redirect_pc = id_ex_pc_plus4;
        end else begin
            redirect_pc = branch_jump_target;
        end
    end

    // Architectural resume PC tracker
    always @(posedge clk) begin
        if (!rst_n) begin
            resume_pc_reg <= RESET_VECTOR;
        end else if (trap_taken) begin
            resume_pc_reg <= trap_vector;
        end else if (mret_exec) begin
            resume_pc_reg <= mepc;
        end else if (wfi_enter) begin
            resume_pc_reg <= id_ex_pc_plus4;
        end else if (branch_jump_exec) begin
            resume_pc_reg <= branch_jump_target;
        end else if (instr_retire) begin
            resume_pc_reg <= id_ex_pc_plus4;
        end
    end

    // Writeback mux
    assign wb_rd_we   = id_ex_valid && id_ex_rd_we && !ex_stall && !trap_taken;
    assign wb_rd_addr = id_ex_rd_addr;

    always @(*) begin
        if (id_ex_is_jal || id_ex_is_jalr) begin
            wb_rd_wdata = id_ex_pc_plus4;
        end else if (id_ex_is_mdu) begin
            wb_rd_wdata = mdu_result;
        end else if (id_ex_is_load) begin
            wb_rd_wdata = lsu_rdata;
        end else if (id_ex_is_csr) begin
            wb_rd_wdata = csr_rdata;
        end else begin
            wb_rd_wdata = alu_result;
        end
    end

    // Stage 1: Instruction Fetch
    if_stage #(
        .RESET_VECTOR(RESET_VECTOR)
    ) u_if_stage (
        .clk              (clk),
        .rst_n            (rst_n),
        .stall_i          (pipe_stall),
        .flush_i          (pipe_flush),
        .sleep_i          (if_sleep),
        .redirect_valid_i (redirect_valid),
        .redirect_pc_i    (redirect_pc),
        .imem_req_o       (imem_req_o),
        .imem_addr_o      (imem_addr_o),
        .imem_rdata_i     (imem_rdata_i),
        .imem_rvalid_i    (imem_rvalid_i),
        .if_id_valid_o    (if_id_valid),
        .if_id_pc_o       (if_id_pc),
        .if_id_pc_plus4_o (if_id_pc_plus4),
        .if_id_instr_o    (if_id_instr)
    );

    // Register File (read in ID with WB bypass, written in EX/WB)
    regfile u_regfile (
        .clk        (clk),
        .rst_n      (rst_n),
        .rs1_addr_i (rs1_addr),
        .rs2_addr_i (rs2_addr),
        .rs1_data_o (rs1_data),
        .rs2_data_o (rs2_data),
        .rd_we_i    (wb_rd_we),
        .rd_addr_i  (wb_rd_addr),
        .rd_wdata_i (wb_rd_wdata)
    );

    // Stage 2: Instruction Decode
    id_stage u_id_stage (
        .clk                   (clk),
        .rst_n                 (rst_n),
        .stall_i               (pipe_stall),
        .flush_i               (pipe_flush),
        .if_id_valid_i         (if_id_valid),
        .if_id_pc_i            (if_id_pc),
        .if_id_pc_plus4_i      (if_id_pc_plus4),
        .if_id_instr_i         (if_id_instr),
        .rs1_addr_o            (rs1_addr),
        .rs2_addr_o            (rs2_addr),
        .rs1_data_i            (rs1_data),
        .rs2_data_i            (rs2_data),
        .id_ex_valid_o         (id_ex_valid),
        .id_ex_pc_o            (id_ex_pc),
        .id_ex_pc_plus4_o      (id_ex_pc_plus4),
        .id_ex_instr_o         (id_ex_instr),
        .id_ex_rs1_data_o      (id_ex_rs1_data),
        .id_ex_rs2_data_o      (id_ex_rs2_data),
        .id_ex_imm_o           (id_ex_imm),
        .id_ex_rd_addr_o       (id_ex_rd_addr),
        .id_ex_rd_we_o         (id_ex_rd_we),
        .id_ex_alu_op_o        (id_ex_alu_op),
        .id_ex_alu_src_a_pc_o  (id_ex_alu_src_a_pc),
        .id_ex_alu_src_b_imm_o (id_ex_alu_src_b_imm),
        .id_ex_is_branch_o     (id_ex_is_branch),
        .id_ex_is_jal_o        (id_ex_is_jal),
        .id_ex_is_jalr_o       (id_ex_is_jalr),
        .id_ex_funct3_o        (id_ex_funct3),
        .id_ex_is_load_o       (id_ex_is_load),
        .id_ex_is_store_o      (id_ex_is_store),
        .id_ex_is_mdu_o        (id_ex_is_mdu),
        .id_ex_is_csr_o        (id_ex_is_csr),
        .id_ex_csr_addr_o      (id_ex_csr_addr),
        .id_ex_csr_use_imm_o   (id_ex_csr_use_imm),
        .id_ex_is_mret_o       (id_ex_is_mret),
        .id_ex_is_wfi_o        (id_ex_is_wfi),
        .id_ex_is_ecall_o      (id_ex_is_ecall),
        .id_ex_is_ebreak_o     (id_ex_is_ebreak),
        .id_ex_illegal_instr_o (id_ex_illegal_instr)
    );

    // Stage 3: Execute / Memory / Writeback
    alu u_alu (
        .alu_op_i       (id_ex_alu_op),
        .op_a_i         (alu_op_a),
        .op_b_i         (alu_op_b),
        .funct3_i       (id_ex_funct3),
        .rs1_i          (id_ex_rs1_data),
        .rs2_i          (id_ex_rs2_data),
        .result_o       (alu_result),
        .branch_taken_o (alu_branch_taken)
    );

    mdu u_mdu (
        .clk      (clk),
        .rst_n    (rst_n),
        .start_i  (mdu_start),
        .flush_i  (trap_taken),
        .op_i     (id_ex_funct3),
        .op_a_i   (id_ex_rs1_data),
        .op_b_i   (id_ex_rs2_data),
        .result_o (mdu_result),
        .busy_o   (mdu_busy),
        .done_o   (mdu_done)
    );

    lsu u_lsu (
        .clk           (clk),
        .rst_n         (rst_n),
        .req_i         (lsu_req),
        .we_i          (id_ex_is_store),
        .funct3_i      (id_ex_funct3),
        .addr_i        (alu_result),
        .wdata_i       (id_ex_rs2_data),
        .rdata_o       (lsu_rdata),
        .busy_o        (lsu_busy),
        .done_o        (lsu_done),
        .misaligned_o  (lsu_misaligned_unused),
        .dmem_req_o    (dmem_req_o),
        .dmem_we_o     (dmem_we_o),
        .dmem_wstrb_o  (dmem_wstrb_o),
        .dmem_addr_o   (dmem_addr_o),
        .dmem_wdata_o  (dmem_wdata_o),
        .dmem_rdata_i  (dmem_rdata_i),
        .dmem_rvalid_i (dmem_rvalid_i),
        .mmio_valid_o  (mmio_valid_o),
        .mmio_ready_i  (mmio_ready_i),
        .mmio_we_o     (mmio_we_o),
        .mmio_wstrb_o  (mmio_wstrb_o),
        .mmio_addr_o   (mmio_addr_o),
        .mmio_wdata_o  (mmio_wdata_o),
        .mmio_rdata_i  (mmio_rdata_i)
    );

    csr_unit u_csr_unit (
        .clk            (clk),
        .rst_n          (rst_n),
        .csr_en_i       (csr_en),
        .csr_op_i       (id_ex_funct3),
        .csr_addr_i     (id_ex_csr_addr),
        .csr_wdata_i    (csr_wdata),
        .csr_rdata_o    (csr_rdata),
        .csr_illegal_o  (csr_illegal),
        .instr_retire_i (instr_retire),
        .exc_valid_i    (exc_valid),
        .exc_cause_i    (exc_cause),
        .exc_pc_i       (exc_pc),
        .exc_tval_i     (exc_tval),
        .mret_i         (mret_exec),
        .wfi_i          (wfi_enter),
        .irq_ext_i      (csr_irq_ext),
        .irq_timer_i    (csr_irq_timer),
        .trap_taken_o   (trap_taken),
        .trap_vector_o  (trap_vector),
        .mepc_o         (mepc),
        .irq_pending_o  (irq_pending),
        .sleep_o        (csr_sleep)
    );

endmodule
