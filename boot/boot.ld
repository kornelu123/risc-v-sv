/* Boot image: the stub at reset, the device tree at 0x8010_0000, the kernel at
   kernel_entry = 0x8040_0000 (a 4 MB boundary, as RV32 kernels require). All of
   it is in main memory, which starts at 0x8000_0000 (memmap::MEM_BASE). */
ENTRY(_start)

kernel_entry = 0x80400000;

SECTIONS
{
  . = 0x80000000;
  .text.init : { *(.text.init) }

  /* Word the testbench watches to learn the test result. It stays below the
     kernel: a Linux Image's BSS (image_size in its header) extends past the
     end of the file, so anything linked after the kernel would be clobbered. */
  .tohost : { *(.tohost) }

  . = 0x80100000;
  .dtb : { *(.dtb) }

  . = kernel_entry;
  .text : { *(.text .text.*) }
  .rodata : { *(.rodata .rodata.* .srodata .srodata.*) }
  .data : { *(.data .data.* .sdata .sdata.*) }
  .bss : { *(.bss .bss.* .sbss .sbss.* COMMON) }

  /DISCARD/ : { *(.eh_frame) }
}
