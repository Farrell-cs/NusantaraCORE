`ifndef NUSANTARA_DEFS_VH
`define NUSANTARA_DEFS_VH

// RV32 Opcodes
`define OP_LUI               7'b0110111
`define OP_AUIPC             7'b0010111
`define OP_JAL               7'b1101111
`define OP_JALR              7'b1100111
`define OP_BRANCH            7'b1100011
`define OP_LOAD              7'b0000011
`define OP_STORE             7'b0100011
`define OP_IMM               7'b0010011
`define OP_REG               7'b0110011
`define OP_FENCE             7'b0001111
`define OP_SYSTEM            7'b1110011

// ALU Operations (4-bit)
`define ALU_ADD              4'd0
`define ALU_SUB              4'd1
`define ALU_SLL              4'd2
`define ALU_SLT              4'd3
`define ALU_SLTU             4'd4
`define ALU_XOR              4'd5
`define ALU_SRL              4'd6
`define ALU_SRA              4'd7
`define ALU_OR               4'd8
`define ALU_AND              4'd9
`define ALU_PASS_B           4'd10

// MDU Operations (3-bit)
`define MDU_MUL              3'd0
`define MDU_MULH             3'd1
`define MDU_MULHSU           3'd2
`define MDU_MULHU            3'd3
`define MDU_DIV              3'd4
`define MDU_DIVU             3'd5
`define MDU_REM              3'd6
`define MDU_REMU             3'd7

// CSR Addresses (12-bit)
`define CSR_MSTATUS          12'h300
`define CSR_MIE              12'h304
`define CSR_MTVEC            12'h305
`define CSR_MSCRATCH         12'h340
`define CSR_MEPC             12'h341
`define CSR_MCAUSE           12'h342
`define CSR_MTVAL            12'h343
`define CSR_MIP              12'h344
`define CSR_MCYCLE           12'hB00
`define CSR_MINSTRET         12'hB02

// Exception and Interrupt Causes (32-bit)
`define CAUSE_INSTR_MISALIGN 32'h0000_0000
`define CAUSE_ILLEGAL_INSTR  32'h0000_0002
`define CAUSE_BREAKPOINT     32'h0000_0003
`define CAUSE_LOAD_MISALIGN  32'h0000_0004
`define CAUSE_STORE_MISALIGN 32'h0000_0006
`define CAUSE_ECALL_M        32'h0000_000B
`define CAUSE_IRQ_TIMER      32'h8000_0007
`define CAUSE_IRQ_EXT        32'h8000_000B

// Memory Map Base Addresses
`define MEM_IMEM_BASE        32'h0000_0000
`define MEM_DMEM_BASE        32'h2000_0000
`define MEM_MMIO_BASE        32'h4000_0000

// Standard NOP (ADDI x0, x0, 0)
`define INSTR_NOP            32'h0000_0013

`endif
