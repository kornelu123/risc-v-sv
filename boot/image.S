# Linux in place of the stand-in kernel: Buildroot's arch/riscv/boot/Image, a
# flat binary, placed at kernel_entry (boot/boot.ld). KERNEL_FILE names it.
# Linked with boot/boot.S into build/linux/boot.elf (`make linux`).

  .section .text
  .incbin KERNEL_FILE
