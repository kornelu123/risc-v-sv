RISCV_PREFIX ?= riscv64-linux-gnu-
BUILD        ?= build
TEST         ?= test/test

CC      := $(RISCV_PREFIX)gcc
OBJCOPY := $(RISCV_PREFIX)objcopy
OBJDUMP := $(RISCV_PREFIX)objdump
NM      := $(RISCV_PREFIX)nm
CFLAGS_BARE := -march=rv32ima_zicsr_zifencei -mabi=ilp32 -static -mcmodel=medany -fno-pie -no-pie \
           -nostdlib -nostartfiles -Wl,--build-id=none -Wl,--no-warn-rwx-segments
CFLAGS := $(CFLAGS_BARE) -T test/link.ld

RTL := $(shell cat sources.f)
TB  := ulx3s/tb/models/sdram_model.sv ulx3s/tb/models/sd_card_model.sv tb/top.sv
SIM := $(BUILD)/obj_dir/Vt
# Extra Verilator flags for the simulator, e.g. cache shapes:
# SIMFLAGS="-GDC_WAYS=4 -GDC_SETS=16" (tb/top.sv lists the parameters). Use a
# separate BUILD directory per setting: changing it does not rebuild.
SIMFLAGS ?=

# Cache shapes `make cache-configs` runs every suite with (BUILD/cfg-<name>):
# direct-mapped; 4-way; tiny caches (2 sets of 2-word lines) that evict and
# write back all the time, set-associative and direct-mapped.
CACHE_CONFIGS := dm 4way tiny tiny-dm
CFG_dm        := -GIC_WAYS=1 -GDC_WAYS=1
CFG_4way      := -GIC_WAYS=4 -GIC_SETS=16 -GDC_WAYS=4 -GDC_SETS=16
CFG_tiny      := -GIC_SETS=2 -GIC_LINE_WORDS=2 -GDC_SETS=2 -GDC_LINE_WORDS=2
CFG_tiny-dm   := -GIC_WAYS=1 -GIC_SETS=2 -GIC_LINE_WORDS=2 \
                 -GDC_WAYS=1 -GDC_SETS=2 -GDC_LINE_WORDS=2

VFLAGS := --timescale 1ns/1ps -Wno-DECLFILENAME

RISCV_TESTS_DIR := third_party/riscv-tests/isa
# <suite>/<test> names, e.g. rv32um/mul.
RISCV_TESTS := $(patsubst $(RISCV_TESTS_DIR)/%.S,%, \
                 $(wildcard $(RISCV_TESTS_DIR)/rv32ui/*.S $(RISCV_TESTS_DIR)/rv32um/*.S \
                            $(RISCV_TESTS_DIR)/rv32ua/*.S))
# Our own tests in the same minimal environment, for what riscv-tests does not
# cover (e.g. hazards around the multi-cycle divider).
OWN_ISA_TESTS := $(basename $(wildcard test/isa/*.S))

# Machine-mode tests (TODO.md step 1), built with the official riscv-tests
# "p" environment: rv32mi plus our own test/priv/*.S for what rv32mi does not
# check on an M-only hart. pmpaddr needs PMP and breakpoint needs debug
# triggers (Sdtrig); neither is planned yet.
RISCV_ENV_P := third_party/riscv-tests/env/p
PRIV_TESTS  := $(filter-out rv32mi/pmpaddr rv32mi/breakpoint, \
                 $(patsubst $(RISCV_TESTS_DIR)/%.S,%, \
                   $(wildcard $(RISCV_TESTS_DIR)/rv32mi/*.S)))
OWN_PRIV_TESTS := $(basename $(wildcard test/priv/*.S))

# Address of symbol $(2) in ELF $(1), empty if it is not defined.
sym = $$($(NM) $(1) | awk '$$3 == "$(2)" { print $$1 }')

# Testbench arguments for ELF $(1): the image, the `tohost` word, the
# optional `irq_lines` word that drives the external interrupt input, and the
# optional UART input script: <source>.in next to the test's source, e.g.
# test/priv/uart.in for $(BUILD)/test/priv/uart.elf.
sim-args = +bin=$(1:.elf=.bin) +tohost=$(call sym,$(1),tohost) \
           $$(a=$(call sym,$(1),irq_lines); [ -n "$$a" ] && echo +irq=$$a) \
           $$(f=$(1); f=$${f\#$(BUILD)/}; f=$${f%.elf}.in; [ -f "$$f" ] && echo +uart_in=$$f)

# $(call run-tests,<tests>): run $(BUILD)/<test>.bin for each test; one
# PASS/FAIL line per test, log in $(BUILD)/<test>.log, nonzero exit if any
# failed.
define run-tests
@fail=0; for t in $(1); do \
  if $(SIM) $(call sim-args,$(BUILD)/$$t.elf) > $(BUILD)/$$t.log 2>&1; \
  then echo "PASS  $$t"; \
  else echo "FAIL  $$t  ($(BUILD)/$$t.log)"; fail=1; fi; \
done; exit $$fail
endef

.PHONY: all simulate riscv-tests priv-tests sd-tests boot-tests smoke-tests cache-configs lint dasm dtb nommu linux clean
# Keep intermediate .elf files for `make dasm` and the tohost lookup.
.SECONDARY:

all: simulate riscv-tests priv-tests sd-tests boot-tests smoke-tests cache-configs dtb

# Run $(TEST).S with an instruction trace.
simulate: $(SIM) $(BUILD)/$(TEST).bin
	$(SIM) $(call sim-args,$(BUILD)/$(TEST).elf) +trace

# Run rv32ui + rv32um + rv32ua and test/isa/*.S.
riscv-tests: $(SIM) $(RISCV_TESTS:%=$(BUILD)/isa/%.bin) $(OWN_ISA_TESTS:%=$(BUILD)/%.bin)
	$(call run-tests,$(RISCV_TESTS:%=isa/%) $(OWN_ISA_TESTS))

# Run the machine-mode tests.
priv-tests: $(SIM) $(PRIV_TESTS:%=$(BUILD)/isa-p/%.bin) $(OWN_PRIV_TESTS:%=$(BUILD)/%.bin)
	$(call run-tests,$(PRIV_TESTS:%=isa-p/%) $(OWN_PRIV_TESTS))

# Boot (boot/boot.S): the stub enters a stand-in for the kernel with a0 = hart
# id and a1 = the DTB address (test/boot/kernel.S).
boot-tests: $(SIM) $(BUILD)/test/boot/kernel.bin
	$(call run-tests,test/boot/kernel)

# Bare-metal C program (test/smoke/smoke.c): UART output and timer interrupts.
smoke-tests: $(SIM) $(BUILD)/test/smoke/smoke.bin
	$(call run-tests,test/smoke/smoke)

# Main memory on the SD card (test/sd/persist.S): boot from an image holding
# just the program, then again from the image the first run left behind,
# without loading anything else. Each boot counts itself in boot_count and
# flushes, so the image must end with boot_count = 2.
SD_DIR := $(BUILD)/test/sd
sd-tests: $(SIM) $(SD_DIR)/persist.bin
	@rm -f $(SD_DIR)/persist.img && cp $(SD_DIR)/persist.bin $(SD_DIR)/persist.img && \
	  truncate -s 64K $(SD_DIR)/persist.img
	@if $(SIM) $(call sim-args,$(SD_DIR)/persist.elf) +sd_image=$(SD_DIR)/persist.img \
	     > $(SD_DIR)/persist-boot1.log 2>&1 && \
	   $(SIM) +tohost=$(call sym,$(SD_DIR)/persist.elf,tohost) +sd_image=$(SD_DIR)/persist.img \
	     > $(SD_DIR)/persist-boot2.log 2>&1 && \
	   [ "$$(od -A n -t u4 -N 4 -j $$(( 0x$(call sym,$(SD_DIR)/persist.elf,boot_count) - 0x80000000 )) \
	         $(SD_DIR)/persist.img | tr -d ' ')" = 2 ]; \
	then echo "PASS  test/sd/persist"; \
	else echo "FAIL  test/sd/persist  ($(SD_DIR)/persist-boot*.log)"; exit 1; fi
# Run riscv-tests and priv-tests again for each of CACHE_CONFIGS.
cache-configs:
	@$(foreach c,$(CACHE_CONFIGS),echo "== caches: $(c)" && \
	  $(MAKE) --no-print-directory riscv-tests priv-tests BUILD=$(BUILD)/cfg-$(c) \
	    SIMFLAGS="$(CFG_$(c))" &&) true

lint:
	verilator --lint-only --timing -Wall $(VFLAGS) tb/lint.vlt -f sources.f $(TB) --top-module t

dasm: $(BUILD)/$(TEST).elf
	$(OBJDUMP) -d $<

# Device tree blob for the SoC (boot/risc-v-sv.dts), passed to the kernel in a1.
DTB := $(BUILD)/boot/risc-v-sv.dtb
dtb: $(DTB)

$(DTB): boot/risc-v-sv.dts
	@mkdir -p $(@D)
	dtc -I dts -O dtb -o $@ $<

# NOMMU Linux (TODO step 4): Buildroot builds the kernel and the initramfs
# userspace into $(NOMMU_OUT). The external tree is nommu/; Buildroot is pinned
# to BUILDROOT_REV and cloned into $(NOMMU_BR). Not part of `all`: the first
# build takes hours.
BUILDROOT_REV := cdd3776b4ea728fdda5fcde708e25d0a092e6864
NOMMU_BR      := $(BUILD)/nommu/buildroot
NOMMU_OUT     := $(abspath $(BUILD)/nommu/out)
NOMMU_EXT     := $(abspath nommu)

nommu: $(NOMMU_BR)/Makefile
	$(MAKE) -C $(NOMMU_BR) O=$(NOMMU_OUT) BR2_EXTERNAL=$(NOMMU_EXT) risc_v_sv_defconfig
	$(MAKE) -C $(NOMMU_BR) O=$(NOMMU_OUT) BR2_EXTERNAL=$(NOMMU_EXT)

$(NOMMU_BR)/Makefile:
	git init -q $(NOMMU_BR)
	git -C $(NOMMU_BR) fetch -q --depth 1 https://github.com/buildroot/buildroot.git $(BUILDROOT_REV)
	git -C $(NOMMU_BR) checkout -q FETCH_HEAD

# Linux (TODO step 4): the Buildroot Image inside the boot image, run in
# simulation with the UART on stdout. test/linux/shell.in (+uart_in) waits for
# the login prompt, logs in as root and runs a command; its `!` ends the run as
# PASS. LINUX_CYCLES only bounds a run that does not get there.
LINUX_DIR    := $(BUILD)/linux
LINUX_IMAGE  := $(NOMMU_OUT)/images/Image
LINUX_ELF    := $(LINUX_DIR)/boot.elf
LINUX_LOG    := $(LINUX_DIR)/boot.log
LINUX_SCRIPT ?= test/linux/shell.in
LINUX_CYCLES ?= 4000000000

linux: $(SIM) $(LINUX_ELF:.elf=.bin) $(LINUX_SCRIPT)
	@if $(SIM) +bin=$(LINUX_ELF:.elf=.bin) +tohost=$(call sym,$(LINUX_ELF),tohost) \
	  +uart_in=$(LINUX_SCRIPT) +max_cycles=$(LINUX_CYCLES) > $(LINUX_LOG) 2>&1; \
	then echo "PASS  linux ($(LINUX_SCRIPT))"; \
	else echo "FAIL  linux  ($(LINUX_LOG))"; exit 1; fi

$(LINUX_ELF): boot/boot.S boot/image.S boot/boot.ld $(DTB) $(LINUX_IMAGE)
	@mkdir -p $(@D)
	$(CC) $(CFLAGS_BARE) -T boot/boot.ld -DDTB_FILE='"$(DTB)"' -DKERNEL_FILE='"$(LINUX_IMAGE)"' \
	  -o $@ boot/boot.S boot/image.S

$(LINUX_IMAGE):
	$(error $@ is missing; run: make nommu)

clean:
	rm -rf $(BUILD) obj_dir

$(SIM): $(RTL) $(TB) sources.f
	@mkdir -p $(BUILD)
	verilator --binary -j 0 $(VFLAGS) --Mdir $(BUILD)/obj_dir -o Vt $(SIMFLAGS) -f sources.f $(TB) --top-module t

$(BUILD)/isa/%.elf: $(RISCV_TESTS_DIR)/%.S test/env/riscv_test.h test/link.ld
	@mkdir -p $(@D)
	$(CC) $(CFLAGS) -I test/env -I $(RISCV_TESTS_DIR)/macros/scalar -o $@ $<

$(BUILD)/test/isa/%.elf: test/isa/%.S test/env/riscv_test.h test/link.ld
	@mkdir -p $(@D)
	$(CC) $(CFLAGS) -I test/env -I $(RISCV_TESTS_DIR)/macros/scalar -o $@ $<

$(BUILD)/test/sd/%.elf: test/sd/%.S test/env/riscv_test.h test/link.ld
	@mkdir -p $(@D)
	$(CC) $(CFLAGS) -I test/env -I $(RISCV_TESTS_DIR)/macros/scalar -o $@ $<

$(BUILD)/isa-p/%.elf: $(RISCV_TESTS_DIR)/%.S $(RISCV_ENV_P)/riscv_test.h test/link.ld
	@mkdir -p $(@D)
	$(CC) $(CFLAGS) -I $(RISCV_ENV_P) -I $(RISCV_TESTS_DIR)/macros/scalar -o $@ $<

$(BUILD)/test/priv/%.elf: test/priv/%.S $(RISCV_ENV_P)/riscv_test.h test/link.ld
	@mkdir -p $(@D)
	$(CC) $(CFLAGS) -I $(RISCV_ENV_P) -I $(RISCV_TESTS_DIR)/macros/scalar -o $@ $<

$(BUILD)/test/boot/%.elf: boot/boot.S test/boot/%.S boot/boot.ld $(DTB)
	@mkdir -p $(@D)
	$(CC) $(CFLAGS_BARE) -T boot/boot.ld -DDTB_FILE='"$(DTB)"' -o $@ boot/boot.S test/boot/$*.S

$(BUILD)/test/smoke/%.elf: test/smoke/start.S test/smoke/%.c test/link.ld
	@mkdir -p $(@D)
	$(CC) $(CFLAGS) -O2 -ffreestanding -o $@ test/smoke/start.S test/smoke/$*.c

$(RISCV_ENV_P)/riscv_test.h:
	$(error $@ is missing; run: git submodule update --init --recursive)

$(BUILD)/%.elf: %.S test/link.ld
	@mkdir -p $(@D)
	$(CC) $(CFLAGS) -o $@ $<

$(BUILD)/%.bin: $(BUILD)/%.elf
	$(OBJCOPY) -O binary $< $@
