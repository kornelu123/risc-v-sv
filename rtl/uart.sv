// Minimal ns16550a-compatible UART: the register subset Linux's 8250 driver
// uses. Registers are bytes at the start of the window (rtl/memmap.sv); a word
// access takes each byte lane as its own register, reads included (a read
// only has a side effect on the lanes in its byte mask):
//   0  THR (write: transmit the byte)  RBR (read: pop the oldest received
//      byte; 0 when nothing was received)
//      with DLAB=1: DLL, divisor latch low
//   1  IER                             with DLAB=1: DLM, divisor latch high
//   2  IIR (read)                      FCR (write: bit 0 enables the FIFOs,
//                                      bit 1 clears the receive FIFO)
//   3  LCR (bit 7 is DLAB)
//   4  MCR
//   5  LSR (read-only: bit 0 DR, data ready; bits 5 and 6, THRE and TEMT,
//      always set)
//   6  MSR (read: 0; read-only)
//   7  SCR (scratch)
// IIR reports, highest priority first: received data available (0x04) when
// IER bit 0 is set and the receive FIFO is not empty; transmitter empty (0x02)
// whenever IER bit 1 is set, as the transmitter is always empty; else no
// interrupt (0x01). Bits 7:6 are set while the FIFOs are enabled. There is no
// interrupt output yet (the PLIC comes later): Linux polls, reading IIR, so
// these sources must still show there.
// Transmission is instant: tx_valid pulses for one cycle with the byte.
// Reception takes whole bytes: rx_valid with rx_data pushes one into a
// RX_DEPTH-byte FIFO when rx_ready (the FIFO is not full); a byte offered in a
// cycle that clears the FIFO is dropped. There is no serial line, so the
// divisor and LCR have no effect on timing, and no overrun, parity, framing or
// break errors. A word store writes each of its byte lanes separately, and
// DLAB is read as it was before that store.
module uart #(
  parameter int RX_DEPTH = 16       // a power of two
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        sel,
  input  logic        we,
  input  logic [5:0]  addr,       // word address within the window
  input  logic [31:0] wdata,
  input  logic [3:0]  wstrb,      // byte lanes accessed, for reads and writes
  output logic [31:0] rdata,
  output logic        tx_valid,   // one cycle per transmitted byte
  output logic [7:0]  tx_data,
  input  logic        rx_valid,   // a received byte, taken when rx_ready
  input  logic [7:0]  rx_data,
  output logic        rx_ready
);
  localparam int PTR_BITS = $clog2(RX_DEPTH);

  logic [7:0] ier, lcr, mcr, scr, dll, dlm;
  logic       fifo_en;
  wire        dlab = lcr[7];

  // Only words 0 and 1 (bytes 0..7) hold registers.
  wire in_regs = addr[5:1] == 5'd0;

  // ---- Receive FIFO ------------------------------------------------------------
  logic [7:0]          rx_fifo [RX_DEPTH];
  logic [PTR_BITS-1:0] rx_head, rx_tail;
  logic [PTR_BITS:0]   rx_count;

  wire rx_empty = rx_count == '0;
  assign rx_ready = rx_count != (PTR_BITS + 1)'(RX_DEPTH);

  // A read of RBR (byte 0, DLAB clear) pops; FCR bit 1 (byte 2) clears.
  wire rx_pop   = sel && !we && in_regs && !addr[0] && wstrb[0] && !dlab && !rx_empty;
  wire rx_clear = sel && we && in_regs && !addr[0] && wstrb[2] && wdata[17];
  wire rx_push  = rx_valid && rx_ready && !rx_clear;

  always_ff @(posedge clk) begin
    if (!rst_n || rx_clear) begin
      rx_head  <= '0;
      rx_tail  <= '0;
      rx_count <= '0;
    end else begin
      if (rx_push) rx_tail <= rx_tail + 1'b1;
      if (rx_pop)  rx_head <= rx_head + 1'b1;
      rx_count <= rx_count + (PTR_BITS + 1)'(rx_push) - (PTR_BITS + 1)'(rx_pop);
    end
  end

  always_ff @(posedge clk)
    if (rx_push) rx_fifo[rx_tail] <= rx_data;

  // ---- Registers -------------------------------------------------------------
  logic [7:0] iir, lsr;

  always_comb begin
    iir = {{2{fifo_en}}, 6'h01};
    if (ier[0] && !rx_empty) iir[3:0] = 4'h4;
    else if (ier[1])         iir[3:0] = 4'h2;
    lsr = {7'h30, !rx_empty};   // 0x60 | DR
  end

  always_comb begin
    rdata = 32'd0;
    if (sel && in_regs)
      for (int b = 0; b < 4; b++)
        case ({addr[0], 2'(b)})
          3'd0:    rdata[8*b +: 8] = dlab ? dll : rx_empty ? 8'd0 : rx_fifo[rx_head];
          3'd1:    rdata[8*b +: 8] = dlab ? dlm : ier;
          3'd2:    rdata[8*b +: 8] = iir;
          3'd3:    rdata[8*b +: 8] = lcr;
          3'd4:    rdata[8*b +: 8] = mcr;
          3'd5:    rdata[8*b +: 8] = lsr;
          3'd6:    rdata[8*b +: 8] = 8'd0;
          default: rdata[8*b +: 8] = scr;
        endcase
  end

  always_ff @(posedge clk) begin
    tx_valid <= 1'b0;
    if (!rst_n) begin
      ier     <= '0;
      lcr     <= '0;
      mcr     <= '0;
      scr     <= '0;
      dll     <= '0;
      dlm     <= '0;
      fifo_en <= 1'b0;
    end else if (sel && we && in_regs) begin
      for (int b = 0; b < 4; b++)
        if (wstrb[b])
          case ({addr[0], 2'(b)})
            3'd0: if (dlab) dll <= wdata[8*b +: 8];
                  else begin
                    tx_valid <= 1'b1;
                    tx_data  <= wdata[8*b +: 8];
                  end
            3'd1: if (dlab) dlm <= wdata[8*b +: 8];
                  else      ier <= wdata[8*b +: 8];
            3'd2: fifo_en <= wdata[8*b];
            3'd3: lcr <= wdata[8*b +: 8];
            3'd4: mcr <= wdata[8*b +: 8];
            3'd7: scr <= wdata[8*b +: 8];
            default: ;   // LSR, MSR: read-only
          endcase
    end
  end
endmodule
