# UART (rtl/uart.sv): the ns16550a register subset, byte accesses, DLAB,
# IIR, transmit and receive. The bytes it sends are printed by the testbench:
# "OK", a newline, then "go>" three times. Each "go>" asks test/priv/uart.in
# (the testbench's +uart_in script) to type the next line.

#include "riscv_test.h"
#include "test_macros.h"
#include "expect_trap.h"

  .equ UART,     0x10000000
  .equ UART_END, 0x10000100     # first address past the window

# Print "go>" (t1 = UART), so the script types its next line.
#define PUT_GO li t0, 103; sb t0, 0(t1); li t0, 111; sb t0, 0(t1); \
               li t0, 62; sb t0, 0(t1)
# Wait for LSR.DR, then long enough for the rest of a short line to arrive.
#define WAIT_RX 1: lbu t0, 5(t1); andi t0, t0, 1; beqz t0, 1b; \
                li t0, 64; 2: addi t0, t0, -1; bnez t0, 2b

RVTEST_RV32M
RVTEST_CODE_BEGIN

  # Reset: IIR says no interrupt pending, LSR says the transmitter is empty and
  # nothing was received; RBR reads zero.
  TEST_CASE( 2, a0, 0x01, li t1, UART; lbu a0, 2(t1))
  TEST_CASE( 3, a0, 0x60, li t1, UART; lbu a0, 5(t1))
  TEST_CASE( 4, a0, 0,    li t1, UART; lbu a0, 0(t1))

  # IER, LCR, MCR and SCR keep the byte written.
  TEST_CASE( 5, a0, 0x0F, li t1, UART; li t0, 0x0F; sb t0, 1(t1); lbu a0, 1(t1))
  TEST_CASE( 6, a0, 0x03, li t1, UART; li t0, 0x03; sb t0, 3(t1); lbu a0, 3(t1))
  TEST_CASE( 7, a0, 0x13, li t1, UART; li t0, 0x13; sb t0, 4(t1); lbu a0, 4(t1))
  TEST_CASE( 8, a0, 0xA5, li t1, UART; li t0, 0xA5; sb t0, 7(t1); lbu a0, 7(t1))

  # IIR: with IER bit 1 set, "transmitter empty" is pending (the transmitter
  # always is). FCR bit 0 enables the FIFOs: IIR bits 7:6. Without IER bit 1
  # nothing is pending; FCR bit 0 clear turns the FIFO bits off again.
  TEST_CASE( 9, a0, 0x02, li t1, UART; lbu a0, 2(t1))
  TEST_CASE(10, a0, 0xC2, li t1, UART; li t0, 0xC7; sb t0, 2(t1); lbu a0, 2(t1))
  TEST_CASE(11, a0, 0xC1, li t1, UART; li t0, 0x0D; sb t0, 1(t1); lbu a0, 2(t1))
  TEST_CASE(12, a0, 0x01, li t1, UART; sb zero, 2(t1); lbu a0, 2(t1))

  # DLAB (LCR bit 7): offsets 0 and 1 are the divisor latch, not THR and IER.
  TEST_CASE(13, a0, 0x34, li t1, UART; li t0, 0x83; sb t0, 3(t1); li t0, 0x34; \
                       sb t0, 0(t1); lbu a0, 0(t1))
  TEST_CASE(14, a0, 0x12, li t1, UART; li t0, 0x12; sb t0, 1(t1); lbu a0, 1(t1))
  TEST_CASE(15, a0, 0x83, li t1, UART; lbu a0, 3(t1))
  TEST_CASE(16, a0, 0x0D, li t1, UART; li t0, 0x03; sb t0, 3(t1); lbu a0, 1(t1))

  # Transmit: 'O', 'K' and a newline go out; LSR stays empty and idle.
  TEST_CASE(17, a0, 0x60, li t1, UART; li t0, 79; sb t0, 0(t1); li t0, 75; \
                       sb t0, 0(t1); li t0, 10; sb t0, 0(t1); lbu a0, 5(t1))

  # With DLAB set, a store to offset 0 goes to the divisor, not out ('X' is
  # not printed).
  TEST_CASE(18, a0, 0x60, li t1, UART; li t0, 0x83; sb t0, 3(t1); li t0, 88; \
                       sb t0, 0(t1); li t0, 0x03; sb t0, 3(t1); lbu a0, 5(t1))

  # Receive "abc\n". LSR.DR is set.
  TEST_CASE(19, a0, 0x61, li t1, UART; PUT_GO; WAIT_RX; lbu a0, 5(t1))
  # IER bit 0: "data available" is pending, and wins over "transmitter empty".
  TEST_CASE(20, a0, 0x04, li t1, UART; li t0, 0x01; sb t0, 1(t1); lbu a0, 2(t1))
  TEST_CASE(21, a0, 0x04, li t1, UART; li t0, 0x03; sb t0, 1(t1); lbu a0, 2(t1))
  # Reading RBR pops the oldest byte.
  TEST_CASE(22, a0, 97, li t1, UART; lbu a0, 0(t1))
  # Reading the other registers does not pop.
  TEST_CASE(23, a0, 98, li t1, UART; lbu a0, 1(t1); lbu a0, 2(t1); lbu a0, 3(t1); \
                       lbu a0, 5(t1); lbu a0, 0(t1))
  # Neither does reading the divisor latch with DLAB set (DLL = 88 from test 18).
  TEST_CASE(24, a0, 88,   li t1, UART; li t0, 0x83; sb t0, 3(t1); lbu a0, 0(t1); \
                       li t0, 0x03; sb t0, 3(t1))
  TEST_CASE(25, a0, 99, li t1, UART; lbu a0, 0(t1))
  # A word read pops, and sees RBR, IER, IIR and LCR as they were before.
  TEST_CASE(26, a0, 0x0304030A, li t1, UART; lw a0, 0(t1))
  # Empty again: no DR, RBR reads zero, only "transmitter empty" is pending.
  TEST_CASE(27, a0, 0x60, li t1, UART; lbu a0, 5(t1))
  TEST_CASE(28, a0, 0,    li t1, UART; lbu a0, 0(t1))
  TEST_CASE(29, a0, 0x02, li t1, UART; lbu a0, 2(t1))

  # Receive "xy\n", then FCR bit 1 clears the receive FIFO (bit 0 enables it).
  TEST_CASE(30, a0, 0x60, li t1, UART; PUT_GO; WAIT_RX; li t0, 0x03; sb t0, 2(t1); \
                       lbu a0, 5(t1))
  TEST_CASE(31, a0, 0xC2, li t1, UART; lbu a0, 2(t1))

  # Receive "0123456789ABCDEFGHIJ\n", more than the FIFO holds: the rest waits
  # until there is room, and all 21 bytes arrive in order.
  TEST_CASE(32, a0, 21, li t1, UART; PUT_GO; li a0, 0; la a1, rx_line; \
                       3: lbu t0, 5(t1); andi t0, t0, 1; beqz t0, 3b; \
                       lbu t0, 0(t1); add a2, a1, a0; lbu a3, 0(a2); \
                       bne t0, a3, fail; addi a0, a0, 1; li a3, 10; bne t0, a3, 3b)

  # Just past the window nothing is mapped.
  li   a0, UART_END
  expect_trap 33, CAUSE_LOAD_ACCESS, UART_END, lbu a1, 0(a0)

  TEST_PASSFAIL

  .align 2
  .global mtvec_handler
mtvec_handler:
  csrr s2, mcause
  csrr s3, mtval
  csrr s4, mepc
  addi t0, s4, 4
  csrw mepc, t0
  mret

RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN

  TEST_DATA

rx_line:
  .ascii "0123456789ABCDEFGHIJ\n"

RVTEST_DATA_END
