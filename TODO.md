# TODO: towards running Linux

Linux (checked against 7.3-rc7) builds the RISC-V kernel for `rv32ima` +
`zicsr_zifencei` (`arch/riscv/Makefile`). RV32 kernels are only selectable with
`CONFIG_NONPORTABLE=y` (`CONFIG_ARCH_RV32I`). C and F/D are optional.

Two milestones, in order:

1. **NOMMU Linux** — kernel runs in M-mode (`CONFIG_MMU=n`,
   `CONFIG_RISCV_M_MODE=y`), no firmware. Smallest step; proven by
   [mini-rv32ima](https://github.com/cnlohr/mini-rv32ima).
2. **Full Linux** — S/U modes, Sv32 MMU, OpenSBI in M-mode.

Every step ends with a test that must pass in `make` and CI.

## Done

- [x] RV32I, 5-stage pipeline with forwarding, load-use stall, branch flush
- [x] M extension (`rv32um`)
- [x] riscv-tests `rv32ui` + `rv32um` in `make riscv-tests` and GitHub Actions
- [x] Machine mode (step 1 below): `rv32mi` + `test/priv` in `make priv-tests`
      and GitHub Actions
- [x] A, Zifencei, interrupts, multi-cycle divider (step 2 below): `rv32ua`,
      `rv32ui/fence_i`, `test/isa`, `test/priv/interrupts.S`
- [x] Split write-back I/D caches (`rtl/cache.sv`, N-way, tree-PLRU):
      `test/isa/cache.S`, `test/priv/cache_irq.S`, every suite again in
      `make cache-configs`
- [x] Main memory on the SD card: 256 MB at `0x8000_0000` stored on the
      card, cached in the SDRAM in 512-byte blocks (`rtl/sd_mem.sv`, around
      `ulx3s/rtl/sdram.sv` and `ulx3s/rtl/sd_spi.sv`), FLUSH to sync; the
      system boots from the card. `rtl/soc.sv` = core + address decoder
      (`rtl/bus.sv`, `rtl/memmap.sv`) + `rtl/sd_mem.sv`. Every test runs
      against the SDRAM and SD card models (protocol and timing checks);
      `make sd-tests` boots twice from one disk image.

## 1. Core: privileged basics (M-mode)

- [x] **Zicsr**: CSR register file and `csrrw/csrrs/csrrc[i]`. Execute CSR
      instructions at one stage and flush younger instructions after CSR writes.
- [x] **Precise traps**: carry an exception flag + cause down the pipeline,
      take it at one commit stage, squash younger instructions, write
      `mepc/mcause/mtval`, jump to `mtvec`; `mret`.
      Causes: illegal instruction, `ecall`, `ebreak`, misaligned fetch,
      load/store access faults. (`$fatal` in `rtl/control_unit.sv` goes away.)
- [x] **M-mode CSRs**: `mstatus` (MIE/MPIE/MPP), `misa`, `mhartid`,
      `mvendorid/marchid/mimpid` (0), `mtvec`, `mscratch`, `mepc`, `mcause`,
      `mtval`, `mie`, `mip`.
- [x] `wfi` (see step 2: it now sleeps).
- [x] **Zicntr**: `cycle/time/instret` (+ `cycleh/timeh/instreth` on RV32).
      `time` and `timeh` read the CLINT's `mtime`.
- [x] `mhpmcounter3–31` (+`h`), `mhpmevent3–31`: read-only 0 (writes ignored),
      as the spec allows; `mconfigptr` reads 0 (no configuration structure).
      Acceptance: `test/priv/mmode.S` tests 21–30.
- [x] **Test infra**: tests end by writing `tohost` (testbench watches it), so
      `ecall` is free to become a real trap. `make priv-tests` builds `rv32mi`
      with the official riscv-tests `p` environment, plus `test/priv/mmode.S`
      for what `rv32mi` does not check on an M-only hart.
      Acceptance: `rv32ui`, `rv32um` still pass; `make priv-tests` passes and
      runs in CI.

## 2. Core: remaining Linux ISA requirements

- [x] **A extension**: `lr.w/sc.w` (reservation valid bit + address; cleared on
      trap/`sc`) and `amo*.w` (read-modify-write in MEM; a single cycle with
      the asynchronous memory model, more with block RAM).
      Acceptance: `rv32ua`.
- [x] **Zifencei**: `fence.i` flushes the pipeline and refetches.
      Acceptance: `rv32ui/fence_i`, `test/isa/fence_i.S` (stale instructions
      already in the pipeline).
- [x] **Interrupts**: timer, software and external interrupts via `mie/mip`,
      taken at the commit stage like exceptions. Timer and software come from
      the CLINT; the external input comes from the testbench (`irq_lines`) until the PLIC.
      Acceptance: `test/priv/interrupts.S`.
- [x] Iterative divider with an EX stall instead of combinational `/` and `%`
      (needed for FPGA timing, not for correctness).
      Acceptance: `rv32um`, `test/isa/div_hazards.S`.
- [x] `wfi` sleeps: fetch stops until an interrupt enabled in `mie` is
      pending (regardless of `mstatus.MIE`); a taken interrupt then has
      `mepc` = `wfi` + 4. Acceptance: `test/priv/interrupts.S` tests 18–23.

## 3. SoC: memory and devices

- [x] **ULX3S drivers** (`ulx3s/`): SDRAM controller (bursts of up to 8
      32-bit words for cache lines, open-row policy, 32/64 MB parts) and SD
      card controller (SPI mode, 512-byte blocks), each with a
      protocol/timing-checking simulation model. Not on hardware yet.
- [x] Attach the SDRAM and the SD card: the card is main memory, the SDRAM
      a direct-mapped cache of it (README "Main memory on the SD card").
      Tested in simulation only.
- [ ] Memory: evictions only write back on a miss or on FLUSH (no background
      write-back, so a power cut loses unflushed data); a set-associative
      SDRAM cache would avoid the ping-pong between blocks 32 MB apart.
- [x] **Memory map + bus**: main memory and the controller's registers are
      decoded; devices are uncached (single-word accesses with byte enables,
      naturally aligned, no atomics). Fetches outside memory, device windows
      included, raise instruction access faults (`mcause` 1, `mtval` = pc;
      `test/priv/fetch_fault.S`). The bus's zero answer for unmapped requests
      only guards against core bugs. Acceptance: `make priv-tests`, `make sd-tests`.
- [x] **CLINT**: `mtime`, `mtimecmp`, `msip` (machine timer/software
      interrupts). Acceptance: `test/priv/clint.S`, `test/priv/interrupts.S`.
- [x] **UART**: ns16550a-compatible subset (THR/RBR/IER/IIR/FCR/LCR/MCR/LSR/
      MSR/SCR, DLAB divisor latch) for the console, with a 16-byte receive
      FIFO. IIR reports received data and an empty transmitter even without an
      interrupt line, as Linux's polling needs. The testbench prints
      transmitted characters and types `+uart_in` scripts.
      Acceptance: `test/priv/uart.S` with `test/priv/uart.in`.
- [ ] UART on the board: serial TX/RX at a real baud rate (the divisor) to the
      ULX3S's FT231X (US1). The SoC UART moves whole bytes, instantly.
- [x] **Device tree** (`boot/risc-v-sv.dts`, `make dtb`): CPU (`riscv,isa-base`,
      `riscv,isa-extensions`), memory, CLINT, UART, `chosen/stdout-path`.
      Acceptance: `make dtb` compiles it with no warnings.
- [x] **Boot** (`boot/boot.S`, `boot/boot.ld`): reset runs a stub that enters the
      kernel at 0x8040_0000 (4 MB-aligned) with `a0` = hart id and `a1` = DTB
      address (0x8010_0000); both are linked into the image. Acceptance:
      `make boot-tests`, where `test/boot/kernel.S` stands in for the kernel and
      checks `a0`, `a1`, and the FDT magic. `boot/image.S` wraps the Buildroot
      Image for `make linux` (step 4).
- [x] Bare-metal smoke test (`test/smoke/smoke.c`): C program printing over the UART
      and taking three machine timer interrupts. Acceptance: `make smoke-tests`.

## 4. Milestone: NOMMU Linux

- [x] Kernel config: `CONFIG_NONPORTABLE=y`, `CONFIG_ARCH_RV32I=y`,
      `CONFIG_MMU=n`, `CONFIG_RISCV_M_MODE=y`, no FPU, no C if not implemented.
      Linux 6.18.7, `nommu_virt_defconfig` + `nommu/board/risc-v-sv/linux.fragment`.
- [x] Buildroot `rv32ima` NOMMU userspace (uClibc, BusyBox); initramfs built
      into the kernel. `make nommu` (`nommu/`, Buildroot pinned).
- [ ] Boot to a shell in simulation. Expect slow Verilator runs; add a
      `+max_cycles` large enough and a UART-only (no trace) mode.
- [ ] Linux and the persistent memory: the kernel sees 256 MB of ordinary
      RAM (device tree `memory` node). It must call FENCE.I + FLUSH to sync
      (e.g. on `sync`/shutdown), or nothing reaches the card. A root
      filesystem has to live inside that memory (e.g. a RAM-disk region the
      kernel does not otherwise use). Every first touch of a block costs
      ~0.35 ms, and dirty evictions wear the card.

## 5. Core + SoC: S/U modes and MMU

- [ ] **S and U modes**: `medeleg/mideleg`, S-mode CSRs (`sstatus`, `stvec`,
      `sepc`, `scause`, `stval`, `sscratch`, `sie`, `sip`, `satp`), `sret`,
      `mstatus` fields MPP/SPP/SUM/MXR/MPRV.
- [ ] **Sv32**: hardware page-table walker, I/D TLBs, `sfence.vma`,
      instruction/load/store page faults, permission checks; A/D bits either
      set by hardware or reported as page faults.
      Acceptance: `rv32si` and the riscv-tests `v` environment.
- [ ] **PLIC** for UART (external) interrupts.
- [ ] **OpenSBI** (`fw_jump` or `fw_dynamic`, generic platform with FDT).
      Check whether it boots with no PMP regions before implementing PMP.

## 6. Milestone: full Linux

- [ ] Kernel with `CONFIG_MMU=y`, OpenSBI, Buildroot `rv32ima` userspace.
- [ ] Boot to a shell in simulation, then on the FPGA.

## Later / optional

- [ ] C extension (most prebuilt userspaces assume it).
- [ ] F/D for hard-float userspace (otherwise build soft-float `ilp32`).
- [ ] FPGA: synchronous BRAM for the caches (lookups are combinational now,
      so they map to LUT RAM), DSP multiplier, DDR controller, timing
      closure.
- [ ] Compliance against a reference model with
      [riscv-arch-test](https://github.com/riscv-non-isa/riscv-arch-test).

## Risks

- RV32 is behind `NONPORTABLE`, and the kernel community is discussing the
  future of 32-bit support (https://lwn.net/Articles/1035727). RV64 is the
  safer long-term target for full Linux.
- A 2024 patch proposed deprecating RISC-V `CONFIG_MMU=n`
  (lists.infradead.org/pipermail/linux-riscv/2024-February/049602.html);
  NOMMU is still present in 7.3-rc7 but niche.
