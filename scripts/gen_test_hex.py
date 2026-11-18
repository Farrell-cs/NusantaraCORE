#!/usr/bin/env python3
"""
NusantaraCORE RV32IM + Zicsr Mini-Assembler and Verification Firmware Generator.

Generates tb/test_prog.hex (32-bit hex words for $readmemh) exercising:
  Stage 1: RV32I ALU imm/reg ops, LUI, AUIPC, x0 write protection
  Stage 2: Pipeline RAW hazards (ALU->ALU, load-use, branch/jump shadow flush)
  Stage 3: Control flow (BEQ/BNE/BLT/BGE/BLTU/BGEU, JAL, JALR, FENCE)
  Stage 4: Load/Store all widths & lanes (SB/SH/SW, LB/LBU/LH/LHU/LW)
  Stage 5: RV32M (MUL/MULH/MULHSU/MULHU/DIV/DIVU/REM/REMU + corner cases)
  Stage 6: Zicsr (CSRRW/S/C/WI/SI/CI, mcycle, minstret, mtvec)
  Stage 7: Mixed-signal analog workflow (COMP_THRESH, ADC_START, WFI sleep,
           EOC external IRQ trap, mcause check, ADC_DATA read, MUL/DIV scaling,
           DAC_DATA & GPIO_OUT write, MRET return, PASS signature)
"""

import os
import sys

# Memory Map
MEM_IMEM_BASE = 0x0000_0000
MEM_DMEM_BASE = 0x2000_0000
MEM_MMIO_BASE = 0x4000_0000

# DMEM test mailbox addresses
ADDR_TEST_RESULT   = MEM_DMEM_BASE + 0x000  # 0xCAFE_BABE on PASS, 0xDEAD_xxxx on FAIL
ADDR_TEST_STAGE    = MEM_DMEM_BASE + 0x004  # Current stage number
ADDR_TEST_ACTUAL   = MEM_DMEM_BASE + 0x008  # Failing actual value
ADDR_TEST_EXPECTED = MEM_DMEM_BASE + 0x00C  # Failing expected value
ADDR_SCRATCH_BASE  = MEM_DMEM_BASE + 0x100  # Load/store scratch buffer
ADDR_ISR_FLAG      = MEM_DMEM_BASE + 0x120
ADDR_ISR_MCAUSE    = MEM_DMEM_BASE + 0x124
ADDR_ISR_SCALED    = MEM_DMEM_BASE + 0x128

# MMIO offsets (analog_afe_stub)
MMIO_CTRL        = 0x00
MMIO_STATUS      = 0x04
MMIO_ADC_DATA    = 0x08
MMIO_DAC_DATA    = 0x0C
MMIO_COMP_THRESH = 0x10
MMIO_GPIO_OUT    = 0x14

# CSR addresses
CSR_MSTATUS  = 0x300
CSR_MIE      = 0x304
CSR_MTVEC    = 0x305
CSR_MSCRATCH = 0x340
CSR_MEPC     = 0x341
CSR_MCAUSE   = 0x342
CSR_MTVAL    = 0x343
CSR_MIP      = 0x344
CSR_MCYCLE   = 0xB00
CSR_MINSTRET = 0xB02

# Testbench stimulus constants (must match tb/tb_nusantara_soc.v)
ADC_SAMPLE_VAL = 0x6B8           # 1720 decimal
DAC_SCALED_EXP = (ADC_SAMPLE_VAL * 3) // 4  # 1290 = 0x50A
GPIO_EXP       = DAC_SCALED_EXP & 0xF       # 0xA
PASS_SIGNATURE = 0xCAFE_BABE


def u32(val):
    return val & 0xFFFF_FFFF


def s32(val):
    val &= 0xFFFF_FFFF
    return val - 0x1_0000_0000 if (val & 0x8000_0000) else val


class RV32Assembler:
    """Two-pass RV32IM + Zicsr assembler."""

    def __init__(self, base_addr=0):
        self.base_addr = base_addr
        self.items = []      # list of (pc, lambda_or_word, text)
        self.labels = {}     # label -> byte address
        self.pc = base_addr

    def label(self, name):
        if name in self.labels:
            raise ValueError(f"Duplicate label: {name}")
        self.labels[name] = self.pc

    def _emit(self, encoder, text=""):
        pc = self.pc
        self.items.append((pc, encoder, text))
        self.pc += 4

    # Encoding helpers
    @staticmethod
    def _enc_r(opcode, rd, funct3, rs1, rs2, funct7):
        return ((funct7 & 0x7F) << 25) | ((rs2 & 0x1F) << 20) | ((rs1 & 0x1F) << 15) | \
               ((funct3 & 0x7) << 12) | ((rd & 0x1F) << 7) | (opcode & 0x7F)

    @staticmethod
    def _enc_i(opcode, rd, funct3, rs1, imm):
        if imm < -2048 or imm > 2047:
            raise ValueError(f"I-type immediate out of range: {imm}")
        return ((imm & 0xFFF) << 20) | ((rs1 & 0x1F) << 15) | \
               ((funct3 & 0x7) << 12) | ((rd & 0x1F) << 7) | (opcode & 0x7F)

    @staticmethod
    def _enc_s(opcode, funct3, rs1, rs2, imm):
        if imm < -2048 or imm > 2047:
            raise ValueError(f"S-type immediate out of range: {imm}")
        imm12 = imm & 0xFFF
        return (((imm12 >> 5) & 0x7F) << 25) | ((rs2 & 0x1F) << 20) | ((rs1 & 0x1F) << 15) | \
               ((funct3 & 0x7) << 12) | ((imm12 & 0x1F) << 7) | (opcode & 0x7F)

    @staticmethod
    def _enc_b(opcode, funct3, rs1, rs2, offset):
        if offset % 2 != 0 or offset < -4096 or offset > 4094:
            raise ValueError(f"B-type offset out of range: {offset}")
        imm = offset & 0x1FFF
        b12   = (imm >> 12) & 0x1
        b10_5 = (imm >> 5)  & 0x3F
        b4_1  = (imm >> 1)  & 0xF
        b11   = (imm >> 11) & 0x1
        return (b12 << 31) | (b10_5 << 25) | ((rs2 & 0x1F) << 20) | ((rs1 & 0x1F) << 15) | \
               ((funct3 & 0x7) << 12) | (b4_1 << 8) | (b11 << 7) | (opcode & 0x7F)

    @staticmethod
    def _enc_u(opcode, rd, imm20):
        return ((imm20 & 0xFFFFF) << 12) | ((rd & 0x1F) << 7) | (opcode & 0x7F)

    @staticmethod
    def _enc_j(opcode, rd, offset):
        if offset % 2 != 0 or offset < -1048576 or offset > 1048574:
            raise ValueError(f"J-type offset out of range: {offset}")
        imm = offset & 0x1FFFFF
        b20    = (imm >> 20) & 0x1
        b10_1  = (imm >> 1)  & 0x3FF
        b11    = (imm >> 11) & 0x1
        b19_12 = (imm >> 12) & 0xFF
        return (b20 << 31) | (b10_1 << 21) | (b11 << 20) | (b19_12 << 12) | \
               ((rd & 0x1F) << 7) | (opcode & 0x7F)

    def _resolve(self, target, pc):
        if isinstance(target, str):
            if target not in self.labels:
                raise ValueError(f"Undefined label: {target}")
            return self.labels[target] - pc
        return target

    # RV32I U-type
    def lui(self, rd, imm20):
        self._emit(lambda pc: self._enc_u(0x37, rd, imm20), f"lui x{rd}, 0x{imm20 & 0xFFFFF:x}")

    def auipc(self, rd, imm20):
        self._emit(lambda pc: self._enc_u(0x17, rd, imm20), f"auipc x{rd}, 0x{imm20 & 0xFFFFF:x}")

    # RV32I J-type / JALR
    def jal(self, rd, target):
        self._emit(lambda pc: self._enc_j(0x6F, rd, self._resolve(target, pc)), f"jal x{rd}, {target}")

    def jalr(self, rd, rs1, imm=0):
        self._emit(lambda pc: self._enc_i(0x67, rd, 0, rs1, imm), f"jalr x{rd}, x{rs1}, {imm}")

    # RV32I B-type
    def beq(self, rs1, rs2, target):
        self._emit(lambda pc: self._enc_b(0x63, 0, rs1, rs2, self._resolve(target, pc)), f"beq x{rs1}, x{rs2}, {target}")

    def bne(self, rs1, rs2, target):
        self._emit(lambda pc: self._enc_b(0x63, 1, rs1, rs2, self._resolve(target, pc)), f"bne x{rs1}, x{rs2}, {target}")

    def blt(self, rs1, rs2, target):
        self._emit(lambda pc: self._enc_b(0x63, 4, rs1, rs2, self._resolve(target, pc)), f"blt x{rs1}, x{rs2}, {target}")

    def bge(self, rs1, rs2, target):
        self._emit(lambda pc: self._enc_b(0x63, 5, rs1, rs2, self._resolve(target, pc)), f"bge x{rs1}, x{rs2}, {target}")

    def bltu(self, rs1, rs2, target):
        self._emit(lambda pc: self._enc_b(0x63, 6, rs1, rs2, self._resolve(target, pc)), f"bltu x{rs1}, x{rs2}, {target}")

    def bgeu(self, rs1, rs2, target):
        self._emit(lambda pc: self._enc_b(0x63, 7, rs1, rs2, self._resolve(target, pc)), f"bgeu x{rs1}, x{rs2}, {target}")

    # RV32I Loads
    def lb(self, rd, rs1, imm=0):
        self._emit(lambda pc: self._enc_i(0x03, rd, 0, rs1, imm), f"lb x{rd}, {imm}(x{rs1})")

    def lh(self, rd, rs1, imm=0):
        self._emit(lambda pc: self._enc_i(0x03, rd, 1, rs1, imm), f"lh x{rd}, {imm}(x{rs1})")

    def lw(self, rd, rs1, imm=0):
        self._emit(lambda pc: self._enc_i(0x03, rd, 2, rs1, imm), f"lw x{rd}, {imm}(x{rs1})")

    def lbu(self, rd, rs1, imm=0):
        self._emit(lambda pc: self._enc_i(0x03, rd, 4, rs1, imm), f"lbu x{rd}, {imm}(x{rs1})")

    def lhu(self, rd, rs1, imm=0):
        self._emit(lambda pc: self._enc_i(0x03, rd, 5, rs1, imm), f"lhu x{rd}, {imm}(x{rs1})")

    # RV32I Stores
    def sb(self, rs2, rs1, imm=0):
        self._emit(lambda pc: self._enc_s(0x23, 0, rs1, rs2, imm), f"sb x{rs2}, {imm}(x{rs1})")

    def sh(self, rs2, rs1, imm=0):
        self._emit(lambda pc: self._enc_s(0x23, 1, rs1, rs2, imm), f"sh x{rs2}, {imm}(x{rs1})")

    def sw(self, rs2, rs1, imm=0):
        self._emit(lambda pc: self._enc_s(0x23, 2, rs1, rs2, imm), f"sw x{rs2}, {imm}(x{rs1})")

    # RV32I ALU Immediate
    def addi(self, rd, rs1, imm):
        self._emit(lambda pc: self._enc_i(0x13, rd, 0, rs1, imm), f"addi x{rd}, x{rs1}, {imm}")

    def slti(self, rd, rs1, imm):
        self._emit(lambda pc: self._enc_i(0x13, rd, 2, rs1, imm), f"slti x{rd}, x{rs1}, {imm}")

    def sltiu(self, rd, rs1, imm):
        self._emit(lambda pc: self._enc_i(0x13, rd, 3, rs1, imm), f"sltiu x{rd}, x{rs1}, {imm}")

    def xori(self, rd, rs1, imm):
        self._emit(lambda pc: self._enc_i(0x13, rd, 4, rs1, imm), f"xori x{rd}, x{rs1}, {imm}")

    def ori(self, rd, rs1, imm):
        self._emit(lambda pc: self._enc_i(0x13, rd, 6, rs1, imm), f"ori x{rd}, x{rs1}, {imm}")

    def andi(self, rd, rs1, imm):
        self._emit(lambda pc: self._enc_i(0x13, rd, 7, rs1, imm), f"andi x{rd}, x{rs1}, {imm}")

    def slli(self, rd, rs1, shamt):
        self._emit(lambda pc: self._enc_r(0x13, rd, 1, rs1, shamt & 0x1F, 0x00), f"slli x{rd}, x{rs1}, {shamt}")

    def srli(self, rd, rs1, shamt):
        self._emit(lambda pc: self._enc_r(0x13, rd, 5, rs1, shamt & 0x1F, 0x00), f"srli x{rd}, x{rs1}, {shamt}")

    def srai(self, rd, rs1, shamt):
        self._emit(lambda pc: self._enc_r(0x13, rd, 5, rs1, shamt & 0x1F, 0x20), f"srai x{rd}, x{rs1}, {shamt}")

    # RV32I ALU Register
    def add(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 0, rs1, rs2, 0x00), f"add x{rd}, x{rs1}, x{rs2}")

    def sub(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 0, rs1, rs2, 0x20), f"sub x{rd}, x{rs1}, x{rs2}")

    def sll(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 1, rs1, rs2, 0x00), f"sll x{rd}, x{rs1}, x{rs2}")

    def slt(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 2, rs1, rs2, 0x00), f"slt x{rd}, x{rs1}, x{rs2}")

    def sltu(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 3, rs1, rs2, 0x00), f"sltu x{rd}, x{rs1}, x{rs2}")

    def xor(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 4, rs1, rs2, 0x00), f"xor x{rd}, x{rs1}, x{rs2}")

    def srl(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 5, rs1, rs2, 0x00), f"srl x{rd}, x{rs1}, x{rs2}")

    def sra(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 5, rs1, rs2, 0x20), f"sra x{rd}, x{rs1}, x{rs2}")

    def or_(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 6, rs1, rs2, 0x00), f"or x{rd}, x{rs1}, x{rs2}")

    def and_(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 7, rs1, rs2, 0x00), f"and x{rd}, x{rs1}, x{rs2}")

    # RV32M
    def mul(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 0, rs1, rs2, 0x01), f"mul x{rd}, x{rs1}, x{rs2}")

    def mulh(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 1, rs1, rs2, 0x01), f"mulh x{rd}, x{rs1}, x{rs2}")

    def mulhsu(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 2, rs1, rs2, 0x01), f"mulhsu x{rd}, x{rs1}, x{rs2}")

    def mulhu(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 3, rs1, rs2, 0x01), f"mulhu x{rd}, x{rs1}, x{rs2}")

    def div(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 4, rs1, rs2, 0x01), f"div x{rd}, x{rs1}, x{rs2}")

    def divu(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 5, rs1, rs2, 0x01), f"divu x{rd}, x{rs1}, x{rs2}")

    def rem(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 6, rs1, rs2, 0x01), f"rem x{rd}, x{rs1}, x{rs2}")

    def remu(self, rd, rs1, rs2):
        self._emit(lambda pc: self._enc_r(0x33, rd, 7, rs1, rs2, 0x01), f"remu x{rd}, x{rs1}, x{rs2}")

    # System / Fence / Zicsr
    def fence(self):
        self._emit(lambda pc: 0x0FF0_000F, "fence")

    def ecall(self):
        self._emit(lambda pc: 0x0000_0073, "ecall")

    def ebreak(self):
        self._emit(lambda pc: 0x0010_0073, "ebreak")

    def mret(self):
        self._emit(lambda pc: 0x3020_0073, "mret")

    def wfi(self):
        self._emit(lambda pc: 0x1050_0073, "wfi")

    def _enc_csr(self, rd, funct3, rs1_or_uimm, csr):
        return ((csr & 0xFFF) << 20) | ((rs1_or_uimm & 0x1F) << 15) | \
               ((funct3 & 0x7) << 12) | ((rd & 0x1F) << 7) | 0x73

    def csrrw(self, rd, csr, rs1):
        self._emit(lambda pc: self._enc_csr(rd, 1, rs1, csr), f"csrrw x{rd}, 0x{csr:03x}, x{rs1}")

    def csrrs(self, rd, csr, rs1):
        self._emit(lambda pc: self._enc_csr(rd, 2, rs1, csr), f"csrrs x{rd}, 0x{csr:03x}, x{rs1}")

    def csrrc(self, rd, csr, rs1):
        self._emit(lambda pc: self._enc_csr(rd, 3, rs1, csr), f"csrrc x{rd}, 0x{csr:03x}, x{rs1}")

    def csrrwi(self, rd, csr, uimm):
        self._emit(lambda pc: self._enc_csr(rd, 5, uimm, csr), f"csrrwi x{rd}, 0x{csr:03x}, {uimm}")

    def csrrsi(self, rd, csr, uimm):
        self._emit(lambda pc: self._enc_csr(rd, 6, uimm, csr), f"csrrsi x{rd}, 0x{csr:03x}, {uimm}")

    def csrrci(self, rd, csr, uimm):
        self._emit(lambda pc: self._enc_csr(rd, 7, uimm, csr), f"csrrci x{rd}, 0x{csr:03x}, {uimm}")

    # Pseudo-instructions
    def nop(self):
        self.addi(0, 0, 0)

    def j(self, target):
        self.jal(0, target)

    def li(self, rd, val):
        val = u32(val)
        sval = s32(val)
        if -2048 <= sval <= 2047:
            self.addi(rd, 0, sval)
        else:
            lo = val & 0xFFF
            if lo >= 0x800:
                lo -= 0x1000
                hi = ((val >> 12) + 1) & 0xFFFFF
            else:
                hi = (val >> 12) & 0xFFFFF
            self.lui(rd, hi)
            if lo != 0:
                self.addi(rd, rd, lo)

    def la(self, rd, label_name):
        """Load exact address of label (fits in 12-bit offset from PC or 32-bit absolute)."""
        def _enc_auipc(pc):
            delta = self._resolve(label_name, pc)
            lo = delta & 0xFFF
            if lo >= 0x800:
                hi = ((delta >> 12) + 1) & 0xFFFFF
            else:
                hi = (delta >> 12) & 0xFFFFF
            return self._enc_u(0x17, rd, hi)

        def _enc_addi(pc):
            # pc here is auipc_pc + 4, so delta relative to auipc_pc is (label - (pc - 4))
            delta = self._resolve(label_name, pc - 4)
            lo = delta & 0xFFF
            if lo >= 0x800:
                lo -= 0x1000
            return self._enc_i(0x13, rd, 0, rd, lo)

        self._emit(_enc_auipc, f"auipc x{rd}, %pcrel_hi({label_name})")
        self._emit(_enc_addi, f"addi x{rd}, x{rd}, %pcrel_lo({label_name})")

    def assemble(self):
        words = []
        listing = []
        for pc, encoder, text in self.items:
            word = u32(encoder(pc))
            words.append(word)
            listing.append((pc, word, text))
        return words, listing


def build_verification_firmware():
    asm = RV32Assembler(MEM_IMEM_BASE)

    # Register convention across tests:
    # x28 (t3) = DMEM base (0x2000_0000)
    # x29 (t4) = MMIO base (0x4000_0000)
    # x30 (t5) = scratch expected value for check_eq
    # x31 (t6) = failure code (0xDEAD_xxxx)
    R_DMEM = 28
    R_MMIO = 29
    R_EXP  = 30
    R_CODE = 31

    fail_id = [0]

    def set_stage(stage_num):
        asm.li(R_EXP, stage_num)
        asm.sw(R_EXP, R_DMEM, 4)  # ADDR_TEST_STAGE

    def check_eq(reg, expected):
        fail_id[0] += 1
        fid = fail_id[0]
        asm.li(R_EXP, expected)
        asm.li(R_CODE, 0xDEAD_0000 | fid)
        lbl_ok = f"_ok_{fid}"
        asm.beq(reg, R_EXP, lbl_ok)
        # Failure path: save actual, expected, fail code, then jump to fail_halt
        asm.sw(reg, R_DMEM, 8)     # ADDR_TEST_ACTUAL
        asm.sw(R_EXP, R_DMEM, 12)  # ADDR_TEST_EXPECTED
        asm.sw(R_CODE, R_DMEM, 0)  # ADDR_TEST_RESULT
        asm.j("fail_halt")
        asm.label(lbl_ok)

    def check_reg_eq(reg_a, reg_b):
        fail_id[0] += 1
        fid = fail_id[0]
        asm.li(R_CODE, 0xDEAD_0000 | fid)
        lbl_ok = f"_ok_{fid}"
        asm.beq(reg_a, reg_b, lbl_ok)
        asm.sw(reg_a, R_DMEM, 8)
        asm.sw(reg_b, R_DMEM, 12)
        asm.sw(R_CODE, R_DMEM, 0)
        asm.j("fail_halt")
        asm.label(lbl_ok)

    # =========================================================================
    # Reset entry (PC = 0x0000_0000)
    # =========================================================================
    asm.label("_start")
    asm.li(R_DMEM, MEM_DMEM_BASE)
    asm.li(R_MMIO, MEM_MMIO_BASE)
    asm.sw(0, R_DMEM, 0)  # Clear result mailbox

    # =========================================================================
    # STAGE 1: RV32I ALU Immediate & Register Ops, LUI, AUIPC, x0 protection
    # =========================================================================
    set_stage(1)

    # x0 write protection
    asm.addi(0, 0, 123)
    asm.lui(0, 0x12345)
    asm.li(1, 0x5555_AAAA)
    asm.add(0, 1, 1)
    check_eq(0, 0)

    # LUI & AUIPC
    asm.lui(2, 0xABCDE)
    check_eq(2, 0xABCDE000)
    auipc_pc = asm.pc
    asm.auipc(3, 0x00002)
    check_eq(3, u32(auipc_pc + 0x2000))

    # ADDI / SLTI / SLTIU / XORI / ORI / ANDI
    asm.addi(4, 0, -10)
    check_eq(4, u32(-10))
    asm.slti(5, 4, -5)       # -10 < -5 -> 1
    check_eq(5, 1)
    asm.slti(5, 4, -10)      # -10 < -10 -> 0
    check_eq(5, 0)
    asm.sltiu(5, 4, 10)      # 0xFFFF_FFF6 < 10 -> 0
    check_eq(5, 0)
    asm.sltiu(5, 4, -1)      # 0xFFFF_FFF6 < 0xFFFF_FFFF -> 1
    check_eq(5, 1)
    asm.li(6, 0x0000_05A5)
    asm.xori(7, 6, 0x0FF)
    check_eq(7, 0x0000_055A)
    asm.ori(7, 6, 0x0F0)
    check_eq(7, 0x0000_05F5)
    asm.andi(7, 6, 0x0F0)
    check_eq(7, 0x0000_00A0)

    # SLLI / SRLI / SRAI
    asm.li(8, 0x8000_0012)
    asm.slli(9, 8, 4)
    check_eq(9, 0x0000_0120)
    asm.srli(9, 8, 4)
    check_eq(9, 0x0800_0001)
    asm.srai(9, 8, 4)
    check_eq(9, 0xF800_0001)

    # Register ALU: ADD, SUB, SLL, SLT, SLTU, XOR, SRL, SRA, OR, AND
    asm.li(10, 0x8000_0005)
    asm.li(11, 0x0000_0003)
    asm.add(12, 10, 11)
    check_eq(12, 0x8000_0008)
    asm.sub(12, 10, 11)
    check_eq(12, 0x8000_0002)
    asm.sll(12, 10, 11)
    check_eq(12, 0x0000_0028)
    asm.slt(12, 10, 11)       # signed: -2^31+5 < 3 -> 1
    check_eq(12, 1)
    asm.sltu(12, 10, 11)      # unsigned: 0x8000_0005 < 3 -> 0
    check_eq(12, 0)
    asm.xor(12, 10, 11)
    check_eq(12, 0x8000_0006)
    asm.srl(12, 10, 11)
    check_eq(12, 0x1000_0000)
    asm.sra(12, 10, 11)
    check_eq(12, 0xF000_0000)
    asm.or_(12, 10, 11)
    check_eq(12, 0x8000_0007)
    asm.and_(12, 10, 11)
    check_eq(12, 0x0000_0001)

    # =========================================================================
    # STAGE 2: Pipeline RAW Hazards (ALU->ALU, Load-Use, Branch Flush)
    # =========================================================================
    set_stage(2)

    # Back-to-back ALU->ALU chain (0-cycle gap between producer & consumer)
    asm.addi(1, 0, 7)
    asm.add(1, 1, 1)         # 14
    asm.addi(1, 1, 5)        # 19
    asm.add(2, 1, 1)         # 38
    asm.sub(3, 2, 1)         # 19
    asm.xor(4, 3, 2)         # 19 ^ 38 = 53
    check_eq(4, 53)

    # Load-use RAW hazard (LW immediately consumed by ADD)
    asm.li(5, 0x1357_2468)
    asm.sw(5, R_DMEM, 0x100)
    asm.lw(6, R_DMEM, 0x100)
    asm.addi(7, 6, 1)        # Immediate use of x6
    asm.add(8, 6, 7)         # Immediate use of both x6 and x7
    check_eq(7, 0x1357_2469)
    check_eq(8, u32(0x1357_2468 + 0x1357_2469))

    # Branch flush test: shadow instructions must NOT execute
    asm.addi(9, 0, 42)
    asm.beq(0, 0, "flush_ok_1")
    asm.addi(9, 0, 99)       # Shadow 1 (must be flushed)
    asm.addi(9, 0, 88)       # Shadow 2 (must be flushed)
    asm.label("flush_ok_1")
    check_eq(9, 42)

    # =========================================================================
    # STAGE 3: All 6 Branches + JAL + JALR + FENCE
    # =========================================================================
    set_stage(3)

    asm.li(1, -5)            # 0xFFFF_FFFB
    asm.li(2, 5)
    asm.li(3, -5)

    # BEQ taken & not-taken
    asm.beq(1, 2, "branch_fail")
    asm.beq(1, 3, "b_beq_ok")
    asm.j("branch_fail")
    asm.label("b_beq_ok")

    # BNE taken & not-taken
    asm.bne(1, 3, "branch_fail")
    asm.bne(1, 2, "b_bne_ok")
    asm.j("branch_fail")
    asm.label("b_bne_ok")

    # BLT taken & not-taken (signed: -5 < 5)
    asm.blt(2, 1, "branch_fail")
    asm.blt(1, 2, "b_blt_ok")
    asm.j("branch_fail")
    asm.label("b_blt_ok")

    # BGE taken & not-taken (signed: 5 >= -5, -5 >= -5)
    asm.bge(1, 2, "branch_fail")
    asm.bge(1, 3, "b_bge_ok1")
    asm.j("branch_fail")
    asm.label("b_bge_ok1")
    asm.bge(2, 1, "b_bge_ok2")
    asm.j("branch_fail")
    asm.label("b_bge_ok2")

    # BLTU taken & not-taken (unsigned: 5 < 0xFFFF_FFFB)
    asm.bltu(1, 2, "branch_fail")
    asm.bltu(2, 1, "b_bltu_ok")
    asm.j("branch_fail")
    asm.label("b_bltu_ok")

    # BGEU taken & not-taken (unsigned: 0xFFFF_FFFB >= 5)
    asm.bgeu(2, 1, "branch_fail")
    asm.bgeu(1, 2, "b_bgeu_ok")
    asm.j("branch_fail")
    asm.label("b_bgeu_ok")

    # JAL + JALR subroutine call (also tests LSB masking on JALR)
    asm.addi(10, 0, 100)
    jal_pc = asm.pc
    asm.jal(1, "sub_add_23")
    asm.addi(11, 0, 0)       # Executes after return!
    check_eq(10, 123)
    check_eq(1, jal_pc + 4)

    # Test JALR with LSB=1 (must clear bit 0) and rd == rs1
    asm.la(5, "jalr_target")
    asm.ori(5, 5, 1)         # Set bit 0 to verify JALR clears it
    jalr_pc = asm.pc
    asm.jalr(5, 5, 0)
    asm.addi(10, 0, 999)     # Must be flushed
    asm.label("jalr_target")
    check_eq(5, jalr_pc + 4)
    check_eq(10, 123)

    # FENCE must execute cleanly as NOP
    asm.fence()
    asm.j("stage3_done")

    asm.label("sub_add_23")
    asm.addi(10, 10, 23)
    asm.jalr(0, 1, 0)
    asm.addi(10, 0, 777)     # Must be flushed

    asm.label("branch_fail")
    asm.li(R_CODE, 0xDEAD_3333)
    asm.sw(R_CODE, R_DMEM, 0)
    asm.j("fail_halt")

    asm.label("stage3_done")

    # =========================================================================
    # STAGE 4: Load/Store All Widths & Byte Lanes (SB/SH/SW, LB/LBU/LH/LHU/LW)
    # =========================================================================
    set_stage(4)

    # Start with known word 0x1122_3344 at 0x2000_0104
    asm.li(1, 0x1122_3344)
    asm.sw(1, R_DMEM, 0x104)
    asm.lw(2, R_DMEM, 0x104)
    check_eq(2, 0x1122_3344)

    # SB to each byte lane: [0]=0x81, [1]=0x7F, [2]=0xFE, [3]=0x05 -> word = 0x05FE_7F81
    asm.li(3, 0x81)
    asm.sb(3, R_DMEM, 0x104)
    asm.li(3, 0x7F)
    asm.sb(3, R_DMEM, 0x105)
    asm.li(3, 0xFE)
    asm.sb(3, R_DMEM, 0x106)
    asm.li(3, 0x05)
    asm.sb(3, R_DMEM, 0x107)

    asm.lw(2, R_DMEM, 0x104)
    check_eq(2, 0x05FE_7F81)

    # LB (sign-extended) and LBU (zero-extended) across all 4 lanes
    asm.lb(4, R_DMEM, 0x104)
    check_eq(4, 0xFFFF_FF81)
    asm.lbu(4, R_DMEM, 0x104)
    check_eq(4, 0x0000_0081)

    asm.lb(4, R_DMEM, 0x105)
    check_eq(4, 0x0000_007F)
    asm.lbu(4, R_DMEM, 0x105)
    check_eq(4, 0x0000_007F)

    asm.lb(4, R_DMEM, 0x106)
    check_eq(4, 0xFFFF_FFFE)
    asm.lbu(4, R_DMEM, 0x106)
    check_eq(4, 0x0000_00FE)

    asm.lb(4, R_DMEM, 0x107)
    check_eq(4, 0x0000_0005)
    asm.lbu(4, R_DMEM, 0x107)
    check_eq(4, 0x0000_0005)

    # SH to lower and upper halfwords: [0..1]=0x80A5, [2..3]=0x7BCD -> word = 0x7BCD_80A5
    asm.li(3, 0x80A5)
    asm.sh(3, R_DMEM, 0x108)
    asm.li(3, 0x7BCD)
    asm.sh(3, R_DMEM, 0x10A)

    asm.lw(2, R_DMEM, 0x108)
    check_eq(2, 0x7BCD_80A5)

    # LH & LHU
    asm.lh(4, R_DMEM, 0x108)
    check_eq(4, 0xFFFF_80A5)
    asm.lhu(4, R_DMEM, 0x108)
    check_eq(4, 0x0000_80A5)

    asm.lh(4, R_DMEM, 0x10A)
    check_eq(4, 0x0000_7BCD)
    asm.lhu(4, R_DMEM, 0x10A)
    check_eq(4, 0x0000_7BCD)

    # =========================================================================
    # STAGE 5: Full RV32M (MUL/MULH/MULHSU/MULHU/DIV/DIVU/REM/REMU + Edge Cases)
    # =========================================================================
    set_stage(5)

    # MUL
    asm.li(1, 12345)
    asm.li(2, -6789)
    asm.mul(3, 1, 2)
    asm.addi(4, 3, 10)       # Also tests MDU->ALU immediate RAW hazard
    check_eq(3, u32(12345 * -6789))
    check_eq(4, u32(12345 * -6789 + 10))

    # MULH (signed x signed upper 32)
    asm.li(1, 0x7FFF_FFFF)
    asm.li(2, 0x7FFF_FFFF)
    asm.mulh(3, 1, 2)
    check_eq(3, u32((0x7FFF_FFFF * 0x7FFF_FFFF) >> 32))

    asm.li(1, 0x8000_0000)   # -2^31
    asm.li(2, 0x8000_0000)   # -2^31
    asm.mulh(3, 1, 2)        # (-2^31)*(-2^31) = 2^62 -> high = 0x4000_0000
    check_eq(3, 0x4000_0000)

    asm.li(1, -2)
    asm.li(2, 3)
    asm.mulh(3, 1, 2)        # -6 -> high = -1 = 0xFFFF_FFFF
    check_eq(3, 0xFFFF_FFFF)

    # MULHSU (signed x unsigned upper 32)
    asm.li(1, -1)            # signed -1
    asm.li(2, 0xFFFF_FFFF)   # unsigned 2^32 - 1
    asm.mulhsu(3, 1, 2)      # -1 * (2^32 - 1) = -2^32 + 1 -> high = -1 = 0xFFFF_FFFF
    check_eq(3, 0xFFFF_FFFF)

    asm.li(1, 0x7FFF_FFFF)   # signed +2^31 - 1
    asm.li(2, 0xFFFF_FFFF)   # unsigned 2^32 - 1
    asm.mulhsu(3, 1, 2)
    check_eq(3, u32((0x7FFF_FFFF * 0xFFFF_FFFF) >> 32))

    # MULHU (unsigned x unsigned upper 32)
    asm.li(1, 0xFFFF_FFFF)
    asm.li(2, 0xFFFF_FFFF)
    asm.mulhu(3, 1, 2)       # (2^32-1)^2 = 2^64 - 2^33 + 1 -> high = 0xFFFF_FFFE
    check_eq(3, 0xFFFF_FFFE)

    # DIV normal signed combinations
    asm.li(1, 100)
    asm.li(2, 7)
    asm.div(3, 1, 2)
    check_eq(3, 14)

    asm.li(1, -100)
    asm.li(2, 7)
    asm.div(3, 1, 2)
    check_eq(3, u32(-14))

    asm.li(1, 100)
    asm.li(2, -7)
    asm.div(3, 1, 2)
    check_eq(3, u32(-14))

    asm.li(1, -100)
    asm.li(2, -7)
    asm.div(3, 1, 2)
    check_eq(3, 14)

    # DIV corner cases: div by 0 and INT_MIN / -1
    asm.li(1, 12345)
    asm.li(2, 0)
    asm.div(3, 1, 2)
    check_eq(3, 0xFFFF_FFFF)

    asm.li(1, -12345)
    asm.div(3, 1, 2)
    check_eq(3, 0xFFFF_FFFF)

    asm.li(1, 0x8000_0000)   # INT_MIN
    asm.li(2, -1)
    asm.div(3, 1, 2)
    check_eq(3, 0x8000_0000)

    # DIVU normal & div by 0
    asm.li(1, 0xFFFF_FFFF)
    asm.li(2, 2)
    asm.divu(3, 1, 2)
    check_eq(3, 0x7FFF_FFFF)

    asm.li(2, 0)
    asm.divu(3, 1, 2)
    check_eq(3, 0xFFFF_FFFF)

    # REM normal signed combinations & corner cases
    asm.li(1, 100)
    asm.li(2, 7)
    asm.rem(3, 1, 2)
    check_eq(3, 2)

    asm.li(1, -100)
    asm.li(2, 7)
    asm.rem(3, 1, 2)
    check_eq(3, u32(-2))

    asm.li(1, 100)
    asm.li(2, -7)
    asm.rem(3, 1, 2)
    check_eq(3, 2)

    asm.li(1, -100)
    asm.li(2, -7)
    asm.rem(3, 1, 2)
    check_eq(3, u32(-2))

    # REM by 0 -> dividend
    asm.li(1, -555)
    asm.li(2, 0)
    asm.rem(3, 1, 2)
    check_eq(3, u32(-555))

    # REM INT_MIN % -1 -> 0
    asm.li(1, 0x8000_0000)
    asm.li(2, -1)
    asm.rem(3, 1, 2)
    check_eq(3, 0)

    # REMU normal & rem by 0
    asm.li(1, 0xFFFF_FFFF)
    asm.li(2, 10)
    asm.remu(3, 1, 2)        # 4294967295 % 10 = 5
    check_eq(3, 5)

    asm.li(1, 0x1234_5678)
    asm.li(2, 0)
    asm.remu(3, 1, 2)
    check_eq(3, 0x1234_5678)

    # =========================================================================
    # STAGE 6: Zicsr Operations + Counters + mtvec
    # =========================================================================
    set_stage(6)

    # CSRRW / CSRRS / CSRRC on mscratch
    asm.li(1, 0x1234_5678)
    asm.csrrw(0, CSR_MSCRATCH, 1)
    asm.li(2, 0x0000_000F)
    asm.csrrs(3, CSR_MSCRATCH, 2)   # old = 0x1234_5678, new = 0x1234_567F
    check_eq(3, 0x1234_5678)
    asm.li(2, 0x0000_00F0)
    asm.csrrc(3, CSR_MSCRATCH, 2)   # old = 0x1234_567F, new = 0x1234_560F
    check_eq(3, 0x1234_567F)
    asm.csrrs(3, CSR_MSCRATCH, 0)   # read-only (rs1=x0)
    check_eq(3, 0x1234_560F)

    # CSRRWI / CSRRSI / CSRRCI on mscratch
    asm.csrrwi(3, CSR_MSCRATCH, 0x15)
    check_eq(3, 0x1234_560F)
    asm.csrrsi(3, CSR_MSCRATCH, 0x0A)  # 0x15 | 0x0A = 0x1F
    check_eq(3, 0x0000_0015)
    asm.csrrci(3, CSR_MSCRATCH, 0x05)  # 0x1F & ~0x05 = 0x1A
    check_eq(3, 0x0000_001F)
    asm.csrrs(3, CSR_MSCRATCH, 0)
    check_eq(3, 0x0000_001A)

    # mcycle & minstret monotonically increment
    asm.csrrs(1, CSR_MCYCLE, 0)
    asm.nop()
    asm.nop()
    asm.csrrs(2, CSR_MCYCLE, 0)
    asm.sltu(3, 1, 2)        # mcycle1 < mcycle2 -> 1
    check_eq(3, 1)

    asm.csrrs(1, CSR_MINSTRET, 0)
    asm.nop()
    asm.csrrs(2, CSR_MINSTRET, 0)
    asm.sltu(3, 1, 2)        # minstret1 < minstret2 -> 1
    check_eq(3, 1)

    # Setup mtvec -> trap_handler
    asm.la(1, "trap_handler")
    asm.csrrw(0, CSR_MTVEC, 1)
    asm.csrrs(2, CSR_MTVEC, 0)
    check_reg_eq(2, 1)

    # =========================================================================
    # STAGE 7: Mixed-Signal Analog Workflow (MMIO + WFI Sleep + EOC IRQ + MRET)
    # =========================================================================
    set_stage(7)

    # 7a. Comparator check with COMP_THRESH = 0x800 (> adc_sample_i = 0x6B8 -> COMP_OUT = 0)
    asm.li(1, 0x800)
    asm.sw(1, R_MMIO, MMIO_COMP_THRESH)
    asm.li(1, 0x100)         # COMP_EN = 1
    asm.sw(1, R_MMIO, MMIO_CTRL)
    asm.lw(2, R_MMIO, MMIO_STATUS)
    asm.andi(2, 2, 0x4)      # bit 2 = COMP_OUT
    check_eq(2, 0)

    # 7b. Comparator check with COMP_THRESH = 0x400 (<= adc_sample_i = 0x6B8 -> COMP_OUT = 1)
    asm.li(1, 0x400)
    asm.sw(1, R_MMIO, MMIO_COMP_THRESH)
    asm.lw(2, R_MMIO, MMIO_STATUS)
    asm.andi(2, 2, 0x4)      # bit 2 = COMP_OUT
    check_eq(2, 4)

    # 7c. Clear ISR mailbox, enable MEIE (bit 11) and MIE (bit 3)
    asm.sw(0, R_DMEM, 0x120) # ISR_FLAG = 0
    asm.sw(0, R_DMEM, 0x124) # ISR_MCAUSE = 0
    asm.sw(0, R_DMEM, 0x128) # ISR_SCALED = 0

    asm.li(1, 0x800)         # MEIE = bit 11
    asm.csrrs(0, CSR_MIE, 1)
    asm.csrrsi(0, CSR_MSTATUS, 0x8)  # MIE = bit 3

    # 7d. Trigger ADC conversion: COMP_EN=1 (bit 8), PGA_GAIN=3 (bits 7:4), ADC_IRQ_EN=1 (bit 1), ADC_START=1 (bit 0)
    asm.li(1, 0x133)
    asm.sw(1, R_MMIO, MMIO_CTRL)

    # 7e. Enter low-noise sleep waiting for ADC EOC interrupt!
    asm.wfi()

    # Execution resumes here after trap_handler executes MRET
    asm.lw(1, R_DMEM, 0x120) # ISR_FLAG
    check_eq(1, 1)

    asm.lw(2, R_DMEM, 0x124) # ISR_MCAUSE
    check_eq(2, 0x8000_000B)

    asm.lw(3, R_DMEM, 0x128) # ISR_SCALED
    check_eq(3, DAC_SCALED_EXP)

    # Verify DAC_DATA & GPIO_OUT readback
    asm.lw(4, R_MMIO, MMIO_DAC_DATA)
    asm.li(7, 0xFFF)
    asm.and_(4, 4, 7)
    check_eq(4, DAC_SCALED_EXP)

    asm.lw(5, R_MMIO, MMIO_GPIO_OUT)
    asm.andi(5, 5, 0xF)
    check_eq(5, GPIO_EXP)

    # Verify MRET restored mstatus.MIE == 1
    asm.csrrs(6, CSR_MSTATUS, 0)
    asm.andi(6, 6, 0x8)
    check_eq(6, 0x8)

    # =========================================================================
    # STAGE 8: ALL TESTS PASSED!
    # =========================================================================
    set_stage(8)
    asm.li(1, PASS_SIGNATURE)
    asm.sw(1, R_DMEM, 0)     # ADDR_TEST_RESULT = 0xCAFE_BABE

    asm.label("pass_loop")
    asm.j("pass_loop")

    asm.label("fail_halt")
    asm.j("fail_halt")

    # =========================================================================
    # Trap Handler (4-byte aligned, pointed to by mtvec)
    # Uses x16..x22 (preserved/dedicated for ISR)
    # =========================================================================
    asm.label("trap_handler")
    # Check mcause == 0x8000_000B (Machine External Interrupt)
    asm.csrrs(16, CSR_MCAUSE, 0)
    asm.sw(16, R_DMEM, 0x124)
    asm.li(17, 0x8000_000B)
    asm.bne(16, 17, "isr_fail")

    # Verify ADC_EOC (bit 1) is set in STATUS
    asm.lw(18, R_MMIO, MMIO_STATUS)
    asm.andi(19, 18, 0x2)
    asm.beq(19, 0, "isr_fail")

    # Read ADC_DATA (also clears sticky ADC_EOC and deasserts IRQ)
    asm.lw(20, R_MMIO, MMIO_ADC_DATA)
    asm.li(21, 0xFFF)
    asm.and_(20, 20, 21)

    # Scale ADC sample using RV32M MUL and DIV: scaled = (adc_data * 3) / 4
    asm.addi(21, 0, 3)
    asm.mul(22, 20, 21)
    asm.addi(21, 0, 4)
    asm.div(22, 22, 21)

    # Write scaled result to DAC_DATA and GPIO_OUT
    asm.sw(22, R_MMIO, MMIO_DAC_DATA)
    asm.sw(22, R_MMIO, MMIO_GPIO_OUT)

    # Record completion in DMEM
    asm.sw(22, R_DMEM, 0x128)
    asm.addi(21, 0, 1)
    asm.sw(21, R_DMEM, 0x120)

    # Return to instruction following WFI
    asm.mret()

    asm.label("isr_fail")
    asm.li(R_CODE, 0xDEAD_7777)
    asm.sw(16, R_DMEM, 8)
    asm.sw(17, R_DMEM, 12)
    asm.sw(R_CODE, R_DMEM, 0)
    asm.j("fail_halt")

    return asm.assemble(), asm.labels


def main():
    script_dir = os.path.dirname(os.path.abspath(__file__))
    repo_root = os.path.dirname(script_dir)
    out_hex = os.path.join(repo_root, "tb", "test_prog.hex")
    out_lst = os.path.join(repo_root, "tb", "test_prog.lst")

    os.makedirs(os.path.dirname(out_hex), exist_ok=True)
    (words, listing), labels = build_verification_firmware()

    # Pad or emit exact image; pad up to 1024 words with NOPs? No, IMEM is 4096 words;
    # emit exact words (plus a few safety NOPs) so $readmemh loads cleanly without warnings.
    # Actually Vivado $readmemh prints a warning if file has fewer words than array size
    # unless padded or ignored; let's pad to 4096 words with 0x00000013 (NOP) so $readmemh
    # fills the entire 4096-word IMEM cleanly with ZERO warnings in both xsim and synthesis!
    IMEM_DEPTH = 4096
    if len(words) > IMEM_DEPTH:
        raise RuntimeError(f"Firmware size {len(words)} words exceeds IMEM_DEPTH {IMEM_DEPTH}")

    with open(out_hex, "w", encoding="ascii", newline="\n") as f:
        for w in words:
            f.write(f"{w:08x}\n")
        for _ in range(IMEM_DEPTH - len(words)):
            f.write("00000013\n")

    addr_to_labels = {}
    for name, addr in labels.items():
        addr_to_labels.setdefault(addr, []).append(name)

    with open(out_lst, "w", encoding="ascii", newline="\n") as f:
        for pc, word, text in listing:
            for lbl in addr_to_labels.get(pc, []):
                f.write(f"\n{lbl}:\n")
            f.write(f"  0x{pc:04x}: {word:08x}    {text}\n")

    print(f"Generated {out_hex}: {len(words)} program words (padded to {IMEM_DEPTH} words)")
    print(f"Generated {out_lst}: disassembly listing")
    print(f"Labels: _start=0x{labels['_start']:04x}, trap_handler=0x{labels['trap_handler']:04x}, "
          f"pass_loop=0x{labels['pass_loop']:04x}, fail_halt=0x{labels['fail_halt']:04x}")
    print(f"ADC stimulus=0x{ADC_SAMPLE_VAL:03x} ({ADC_SAMPLE_VAL}), "
          f"expected DAC=0x{DAC_SCALED_EXP:03x} ({DAC_SCALED_EXP}), expected GPIO=0x{GPIO_EXP:x}")


if __name__ == "__main__":
    main()
