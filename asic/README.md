# NusantaraCORE Sky130 ASIC Flow (LibreLane)

This directory holds the LibreLane Classic RTL-to-GDSII flow for hardening the `nusantara_core` 3-stage RV32IM+Zicsr CPU as a standalone SkyWater 130 nm (`sky130A` / `sky130_fd_sc_hd`) digital macro [1], [2]. Behavioral memories (`imem_sram`, `dmem_sram`) and the analog stub (`analog_afe_stub`) stay outside the hardened core macro so SRAM macros and mixed-signal analog blocks can be integrated cleanly at the SoC level.

## Directory Layout

| File | Purpose |
| :--- | :--- |
| `librelane/config.json` | LibreLane 3.x Classic flow configuration (`nusantara_core`, 50 MHz / 20 ns target, 40% core utilization) |
| `librelane/pin_order.cfg` | Macro edge pin grouping (`#N` IMEM, `#S` DMEM, `#E` MMIO/IRQ/sleep, `#W` clock and reset) |
| `librelane/run_librelane.ps1` | Windows PowerShell wrapper invoking the official LibreLane Docker image |
| `librelane/run_librelane.sh` | WSL2 / Linux Bash wrapper supporting local `--dockerized` CLI or direct container run |

## Prerequisites (Windows 10/11)

LibreLane 3.x targets Linux and macOS (native Windows Python cannot import POSIX signals such as `SIGKILL` or compile `lln-libparse` without MSVC). Run the flow through Docker Desktop backed by WSL2:

1. **Install WSL2**: Open PowerShell as Administrator, run `wsl --install -d Ubuntu-24.04`, and reboot Windows.
2. **Start Docker Desktop**: Launch Docker Desktop after reboot and enable WSL2 integration under **Settings -> Resources -> WSL Integration**.
3. **Verify Docker**: Confirm `docker info` returns cleanly before running the flow.

## Running the Flow

The `ghcr.io/librelane/librelane:3.0.19` container includes `ciel` and automatically downloads the `sky130A` PDK into the mounted cache (`%USERPROFILE%\.ciel` on Windows or `~/.ciel` on WSL2) on the first run.

- **From Windows PowerShell** (no local Linux venv needed):
  ```powershell
  .\asic\librelane\run_librelane.ps1
  ```
  Optional tag:
  ```powershell
  .\asic\librelane\run_librelane.ps1 -RunTag run_50mhz
  ```

- **From WSL2 Ubuntu / Linux**:
  ```bash
  chmod +x asic/librelane/run_librelane.sh
  ./asic/librelane/run_librelane.sh
  ```
  If `librelane` is installed in a WSL2 Python venv (`pip install librelane`), the script automatically invokes `librelane --dockerized`; otherwise it runs the container directly.

## Outputs and Reports

Each run writes artifacts under `asic/librelane/runs/<RUN_TAG>/`:

- **Final signoff views (`final/`)**:
  - `final/gds/nusantara_core.gds` — Tapeout GDSII layout
  - `final/lef/nusantara_core.lef` — Abstract LEF view for SoC-level macro integration
  - `final/def/nusantara_core.def` — Routed DEF layout
  - `final/nl/nusantara_core.nl.v` and `final/pnl/nusantara_core.pnl.v` — Gate-level and power-netlist Verilog
  - `final/lib/` — Multi-corner Liberty timing models for top-level STA
- **Step reports**: Synthesis area/cell counts (`*-yosys-synthesis/`), multi-corner static timing (`*-openroad-stapostpnr/`), Magic DRC (`*-magic-drc/`), and Netgen LVS (`*-netgen-lvs/`).

## Swapping Behavioral SRAMs for Sky130 Macros

Think of `nusantara_core` as a modular engine block with memory connectors facing north and south: `#N` carries the instruction bus (`imem_*`), `#S` carries the data bus (`dmem_*`), and `#E` carries the MMIO/analog interface (`mmio_*`, `irq_*`, `sleep_o`). At SoC integration:

1. **Replace `imem_sram` and `dmem_sram`**: Swap the behavioral Verilog arrays for pre-hardened Sky130 SRAM macros such as OpenRAM (`sky130_sram_2kbyte_1rw1r_32x512_8`, tiled to 16 KB) or DFFRAM macros.
2. **Match the 1-cycle handshake**: Keep a thin synchronous wrapper around the macro so `rvalid_o` stays registered 1 cycle from `req_i` and `dmem_wstrb_o[3:0]` drives the SRAM byte-write mask (`wmask0[3:0]`).
3. **Floorplan alignment**: Place instruction SRAM macros along the north edge of `nusantara_core`, data SRAM macros along the south edge, and the analog AFE macro along the east edge to minimize routing length and digital-to-analog coupling.

## Wiring `sleep_o` to a Sky130 ICG Cell (Low-Noise Analog Sleep)

During `WFI`, `nusantara_core` asserts `sleep_o = 1` until an enabled interrupt arrives. Gating the core clock with a standard Sky130 integrated clock-gating (ICG) cell stops digital clock-tree toggling while the mixed-signal ADC converts, lowering substrate and supply noise.

- **Keep wakeup logic ungated**: Drive `analog_afe_stub`, the timer, and any interrupt synchronizers from the free-running `clk_sys` so end-of-conversion (`irq_ext_i`) can still clear `sleep_o`.
- **Gate only the core clock**: Instantiate `sky130_fd_sc_hd__dlclkp_1` (latch-based rising-edge clock gate) at the SoC top level:

```verilog
wire core_clk_en = ~sleep_o | irq_ext_combined | timer_irq | ~rst_n;
wire clk_core;

sky130_fd_sc_hd__dlclkp_1 u_core_icg (
    .CLK  (clk_sys),
    .GATE (core_clk_en),
    .GCLK (clk_core)
);
```

Connect `clk_core` to `u_core.clk`. Including `irq_ext_combined | timer_irq | ~rst_n` in `core_clk_en` guarantees that the core clock restarts on the exact cycle an interrupt or reset asserts, preventing clock-gate deadlock.

## References

[1] LibreLane Developers, "LibreLane Documentation," Read the Docs, 2025. [Online]. Available: https://librelane.readthedocs.io/

[2] Google and SkyWater Technology, "SkyWater Open Source PDK (SKY130) Documentation," Read the Docs. [Online]. Available: https://skywater-pdk.readthedocs.io/
