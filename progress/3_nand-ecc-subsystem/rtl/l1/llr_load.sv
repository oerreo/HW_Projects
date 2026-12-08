// llr_load: LLR loader (L1), docs/spec/hierarchy.md 3.3, ip1_arch.md 4.2, 8.3. 64-bit beats of int8 LLRs
// (axi_rd_eng data stream, DDR codeword layout 8.3: byte j of a codeword = LLR of variable j, codewords
// back to back) -> saturation to W_CH bits -> column assembly -> LLR buffer words of ldpc_dec_core, with the
// two-half credit of the core.
//
// Input stream (valid/ready): in_valid_i / in_ready_o / in_data_i, byte i of a beat = in_data_i[8i +: 8],
// LPB bytes per beat (8: the DDR beat itself; 16: the lane stream of llr_gen in the top, N4-11, ip2_arch.md 4.3).
// One codeword = N / LPB beats (N = NB * Z, Z a multiple of LPB, so a beat never spans two block columns and a
// codeword starts on a beat). The loader does not know the batch length; it loads codewords as long as beats
// come (the caller sends whole codewords).
// Saturation (golden g_llr_sat, ip1_arch.md 8.3): x -> max(-CH, min(CH, x)), CH = 2^(W_CH-1) - 1; a byte is out
// of range when |x| > CH (-2^(W_CH-1) is out of range too: symmetric range).
// LLR buffer layout (ldpc_dec_core port llr_*, hierarchy.md 3.4): codeword k goes to half h = k mod 2, block
// column c (variables c*Z .. c*Z + Z - 1), D = Z / P words per column: word h*NB*D + c*D + b, lane u
// (bits [u*W_CH +: W_CH]) = variable c*Z + b + D*u (P = Z: lane i = variable c*Z + i).
// Timing: the beats of a column are assembled in col_q; the column's words are written from the cycle after
// its last beat is accepted, one word per cycle (P = Z: one word, written from col_q itself; P < Z: D words,
// written from the staging register stg_q, word b at last beat + 1 + b). While stg_q still has words to write
// the last beat of the next column is held (in_ready_o = 0); the other beats of that column are accepted.
// rdy_o pulses with the last word write of a codeword (allowed by the core: llr_rdy_i may come with the last
// write), sat_cw_o (held until the next codeword's rdy_o) = some byte of that codeword was out of range.
// range_ev_o: 1-cycle pulse the cycle after an accepted beat that had an out-of-range byte (ERR.LLR_RANGE).
// Credit: free_q = halves the loader may write (reset 2). The first beat of a codeword claims a half (held
// with in_ready_o = 0 while free_q = 0); rel_i (core llr_rel_o: the half of a codeword left iteration 1)
// returns one. So the loader never writes a half the core still reads.
// Reset: control (counters, credit, valid bits, event pulse) only; col_q, stg_q and the write address
// registers are datapath (enable only), meaningful while their valid is 1.
// Simulation-only check (tag first): LL_REL rel_i with both halves already free.
module llr_load #(
  parameter  int P    = ldpc_code_pkg::Z,   // lanes, power of two dividing Z
  parameter  int Z    = ldpc_code_pkg::Z,   // lifting size, multiple of 8
  parameter  int NB   = ldpc_code_pkg::NB,  // block columns
  parameter  int W_CH = ldpc_pkg::W_CH,     // channel LLR width 2..8
  parameter  int LPB  = 8,                  // int8 lanes per input beat: 8 or 16 (N4-11)
  localparam int D    = (P > 0 && Z % P == 0) ? Z / P : 1,
  localparam int HAW  = $clog2(2 * NB * D)  // LLR buffer address (two halves)
) (
  input  logic              clk,
  input  logic              rst_n,
  // beat stream (from axi_rd_eng)
  input  logic              in_valid_i,
  output logic              in_ready_o,
  input  logic [LPB*8-1:0]  in_data_i,
  // core LLR buffer write and credit
  input  logic              rel_i,          // pulse: the core released a half
  output logic              llr_we_o,
  output logic [HAW-1:0]    llr_waddr_o,
  output logic [P*W_CH-1:0] llr_wdata_o,
  output logic              rdy_o,          // pulse: a half is loaded (with its last word write)
  output logic              sat_cw_o,       // with rdy_o: the codeword had an out-of-range byte
  output logic              range_ev_o      // pulse: the previous accepted beat had an out-of-range byte
);
  localparam int BPC = Z / LPB;                       // beats per block column
  localparam int KBW = (BPC > 1) ? $clog2(BPC) : 1;
  localparam int CW  = (NB > 1) ? $clog2(NB) : 1;
  localparam int BW  = (D > 1) ? $clog2(D) : 1;
  localparam int CH  = (1 << (W_CH - 1)) - 1;
  localparam int ZW  = Z * W_CH;

  // ---- elaboration checks
  if (LPB != 8 && LPB != 16) $error("llr_load: LPB=%0d must be 8 or 16", LPB);
  if (Z < 8 || Z % LPB != 0) $error("llr_load: Z=%0d must be a multiple of LPB=%0d", Z, LPB);
  if (P < 1 || Z % P != 0 || (P & (P - 1)) != 0) $error("llr_load: P=%0d must be a power of two dividing Z=%0d", P, Z);
  if (NB < 2) $error("llr_load: NB=%0d must be >= 2", NB);
  if (W_CH < 2 || W_CH > 8) $error("llr_load: W_CH=%0d must be 2..8", W_CH);

  // ---- saturation of the LPB bytes of a beat
  localparam logic signed [7:0] PCH = 8'(CH);
  localparam logic signed [7:0] NCH = 8'(-CH);
  logic [LPB*W_CH-1:0] bsat;
  logic [LPB-1:0]      boor;
  for (genvar i = 0; i < LPB; i++) begin : g_sat
    logic signed [7:0] x;
    assign x       = in_data_i[8*i +: 8];
    assign boor[i] = (x > PCH) || (x < NCH);
    assign bsat[W_CH*i +: W_CH] = (x > PCH) ? PCH[W_CH-1:0] : (x < NCH) ? NCH[W_CH-1:0] : x[W_CH-1:0];
  end

  // ---- beat position, credit
  logic [KBW-1:0] kb_q;          // beat in the column
  logic [CW-1:0]  c_q;           // block column
  logic           h_q;           // half of the current codeword
  logic           own_q;         // the current codeword holds its half
  logic [1:0]     free_q;        // halves the loader may claim
  logic           sat_q;         // out-of-range byte in the current codeword (beats so far)
  logic           col_last, cw_last, in_hs, stg_free, claim;

  assign col_last = (32'(kb_q) == BPC - 1);
  assign cw_last  = col_last && (32'(c_q) == NB - 1);
  assign claim    = in_hs && !own_q;
  assign in_hs    = in_valid_i && in_ready_o;

  // ---- column assembly
  logic [ZW-1:0] col_q, col_d;
  always_comb begin
    col_d = col_q;
    col_d[32'(kb_q) * LPB * W_CH +: LPB * W_CH] = bsat;
  end
  always_ff @(posedge clk)
    if (in_hs) col_q <= col_d;

  // ---- write stage
  logic           wv_q;          // a column is being written (D > 1: stg_q valid)
  logic [BW-1:0]  wb_q;          // word of the column written in this cycle
  logic [HAW-1:0] wbase_q;       // address of word 0 of the column
  logic           wlast_q;       // the column is the codeword's last
  logic           satcw_q;
  logic           wdone;         // last word of the column written in this cycle

  assign wdone    = wv_q && (32'(wb_q) == D - 1);
  assign stg_free = !wv_q || wdone;
  assign in_ready_o = (own_q || free_q != 2'd0) && (!col_last || stg_free);

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      kb_q       <= '0;
      c_q        <= '0;
      h_q        <= 1'b0;
      own_q      <= 1'b0;
      free_q     <= 2'd2;
      sat_q      <= 1'b0;
      wv_q       <= 1'b0;
      wb_q       <= '0;
      range_ev_o <= 1'b0;
    end else begin
      range_ev_o <= in_hs && (boor != '0);
      free_q     <= free_q + (rel_i ? 2'd1 : 2'd0) - (claim ? 2'd1 : 2'd0);
      if (in_hs) begin
        kb_q <= col_last ? '0 : kb_q + KBW'(1);
        if (col_last) c_q <= (32'(c_q) == NB - 1) ? '0 : c_q + CW'(1);
        if (cw_last) begin
          own_q <= 1'b0;
          h_q   <= !h_q;
          sat_q <= 1'b0;
        end else begin
          own_q <= 1'b1;
          sat_q <= sat_q || (boor != '0);
        end
      end
      if (in_hs && col_last) begin
        wv_q <= 1'b1;
        wb_q <= '0;
      end else if (wdone) wv_q <= 1'b0;
      else if (wv_q)      wb_q <= wb_q + BW'(1);
    end

  always_ff @(posedge clk)
    if (in_hs && col_last) begin
      wbase_q <= HAW'(32'(h_q) * NB * D + 32'(c_q) * D);
      wlast_q <= cw_last;
      if (cw_last) satcw_q <= sat_q || (boor != '0);
    end

  assign llr_we_o    = wv_q;
  assign llr_waddr_o = wbase_q + HAW'(wb_q);
  assign rdy_o       = wdone && wlast_q;
  assign sat_cw_o    = satcw_q;

  if (D == 1) begin : g_d1
    // the next column's beats overwrite col_q only after the write cycle (its last beat comes >= 1 cycle later)
    assign llr_wdata_o = col_q;
  end else begin : g_dn
    logic [ZW-1:0] stg_q;
    always_ff @(posedge clk)
      if (in_hs && col_last) stg_q <= col_d;
    // word b, lane u = variable b + D*u of the column
    always_comb
      for (int u = 0; u < P; u++)
        llr_wdata_o[u*W_CH +: W_CH] = stg_q[(32'(wb_q) + D * u) * W_CH +: W_CH];
  end

`ifndef SYNTHESIS
  always @(posedge clk)
    if (rst_n === 1'b1 && rel_i === 1'b1 && free_q == 2'd2)
      $error("LL_REL llr_load %m: rel_i with both halves free");
`endif

endmodule
