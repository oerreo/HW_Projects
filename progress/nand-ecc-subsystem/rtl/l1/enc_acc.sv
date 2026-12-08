// enc_acc: IP3 encoder accumulator and parity network (L1), docs/spec/ip3_arch.md 3, code.md 2.3, numeric.md 6.
// Golden: enc_qc (model/src/enc.c) through gd_encode.
//
// Information column c (Z bits, column bit i = information bit c*Z + i) updates every row sum
//   lam_r = sum_c P^{S[r][c]} u_c,   (P^s x)[i] = x[(i + s) mod Z]   (zero block when S[r][c] = -1)
// with NR = MB / RG cyclic shifters (cyc_shift N = Z, W = 1, PIPE 0, shift from the generated table
// ldpc_code_pkg::SHIFT). The rows are processed in RG groups of NR rows, one group per cycle: group g = rows
// g*NR .. g*NR + NR - 1, shifter k serves row g*NR + k. A column taken with col_v_i in cycle t updates group 0 at the
// end of t, group g at the end of t + g. Column 0 of a codeword overwrites the sums (no clear cycle, no reset of the
// sums). RG = 1: one shifter per row, a column per cycle. RG = 2 (default of the core for Z = 128, where a column
// needs 2 input beats anyway): half the shifters, no throughput loss.
// Caller rules: col_c_i and col_i hold for the RG cycles t .. t + RG - 1; col_v_i at most once every RG cycles
// (ENC_RATE otherwise).
// last_o = 1 in the cycle in which the last group of column NI-1 is updated (t + RG - 1); p_o is the codeword parity
// from the next cycle until the next column 0 (LATENCY = RG).
// Parity from the registered sums (combinational, constant rotations are wiring, no shifter):
//   p0 = sum_r lam_r
//   p1 = lam_0 + P^{S[0][NI]} p0,   p_{k+1} = p_k + lam_k + [S[k][NI] >= 0] P^{S[k][NI]} p0   (k = 1 .. MB-2)
// p_o = {p_{MB-1}, .., p_1, p0} (block k at [k*Z +: Z]).
// Code structure required (checked at elaboration, same assumption as the golden): columns NI+1 .. NB-1 are the
// dual diagonal (shift 0 in rows k-1 and k of column NI+k, zero blocks elsewhere), S[0][NI] >= 0, and the p0
// column sums to the identity (shift 0 used by an odd number of rows, every other shift by an even number).
// No backpressure. Reset: the group phase (control) only; the sums are datapath (meaningful after a column 0).
// Simulation-only checks (tag first): ENC_LASTROW the last base row is not satisfied one cycle after last_o
// (cannot happen for a table that passed the elaboration checks; guards the parity network), ENC_RATE col_v_i while
// the groups of the previous column are still being updated.
module enc_acc
  import ldpc_code_pkg::*;
#(
  parameter  int RG  = 1,                           // row groups (cycles per column), divides MB
  localparam int NI  = NB - MB,                     // information block columns
  localparam int CCW = (NI > 1) ? $clog2(NI) : 1    // column index width
) (
  input  logic             clk,
  input  logic             rst_n,
  input  logic             col_v_i,     // a column is taken this cycle
  input  logic [CCW-1:0]   col_c_i,     // its index 0 .. NI-1 (0 starts a codeword), held RG cycles
  input  logic [Z-1:0]     col_i,       // its bits (bit i = information bit col_c_i*Z + i), held RG cycles
  output logic             last_o,      // last group of column NI-1 updated in this cycle
  output logic [MB*Z-1:0]  p_o          // {p_{MB-1}, .., p_1, p0}
);
  localparam int LATENCY = RG;
  localparam int NR      = (RG >= 1) ? MB / RG : MB;   // shifters
  localparam int GW      = (RG > 1) ? $clog2(RG) : 1;

  // ---- elaboration checks of the code structure
  function automatic bit dd_ok();
    int cnt [Z];
    for (int k = 1; k < MB; k++)
      for (int r = 0; r < MB; r++)
        if (SHIFT[r][NI+k] != ((r == k - 1 || r == k) ? 0 : -1)) return 1'b0;
    if (SHIFT[0][NI] < 0) return 1'b0;
    for (int v = 0; v < Z; v++) cnt[v] = 0;
    for (int r = 0; r < MB; r++)
      if (SHIFT[r][NI] >= Z) return 1'b0;
      else if (SHIFT[r][NI] >= 0) cnt[SHIFT[r][NI]]++;
    for (int v = 0; v < Z; v++)
      if ((cnt[v] % 2) != ((v == 0) ? 1 : 0)) return 1'b0;
    return 1'b1;
  endfunction
  localparam bit DD_OK = dd_ok();

  if (MB < 2 || NB <= MB) $error("enc_acc: MB=%0d, NB=%0d: need MB >= 2 and NB > MB", MB, NB);
  if (Z < 2 || (1 << LZ) != Z) $error("enc_acc: Z=%0d must be a power of two >= 2", Z);
  if (RG < 1 || MB % RG != 0) $error("enc_acc: RG=%0d must divide MB=%0d", RG, MB);
  if (!DD_OK) $error("enc_acc: code %s is not dual-diagonal (code.md 2.3)", CODE_NAME);

  // P^s x for a constant s (wiring): lane i = x[(i + s) mod Z]
  function automatic logic [Z-1:0] rotc(input logic [Z-1:0] x, input int s);
    logic [2*Z-1:0] xx = {x, x};
    return xx[s % Z +: Z];
  endfunction

  // ---- group phase: the group updated in this cycle
  logic          upd;           // a group is updated in this cycle
  logic [GW-1:0] grp;           // which one
  if (RG > 1) begin : g_ph
    logic          act_q;       // groups 1 .. RG-1 of the current column pending
    logic [GW-1:0] ph_q;
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) begin
        act_q <= 1'b0;
        ph_q  <= '0;
      end else if (col_v_i && !act_q) begin
        act_q <= 1'b1;
        ph_q  <= GW'(1);
      end else if (act_q) begin
        if (int'(ph_q) == RG - 1) act_q <= 1'b0;
        ph_q <= ph_q + 1'b1;
      end
    assign upd = col_v_i || act_q;
    assign grp = act_q ? ph_q : '0;
`ifndef SYNTHESIS
    always @(posedge clk)
      if (rst_n === 1'b1 && col_v_i === 1'b1 && act_q === 1'b1)
        $error("ENC_RATE enc_acc %m: col_v_i while column %0d is still being updated", col_c_i);
`endif
  end else begin : g_noph
    assign upd = col_v_i;
    assign grp = '0;
  end
  assign last_o = upd && int'(grp) == RG - 1 && int'(col_c_i) == NI - 1;

  // ---- shifters (one per row of a group) and row sums
  logic [Z-1:0] lam_q [MB];
  logic [Z-1:0] rot [NR];
  logic         ren [NR];

  for (genvar k = 0; k < NR; k++) begin : g_sh
    int            s;
    logic [LZ-1:0] sh;
    always_comb begin
      s      = (int'(col_c_i) < NI) ? SHIFT[int'(grp) * NR + k][int'(col_c_i)] : -1;
      ren[k] = s >= 0;
      sh     = ren[k] ? LZ'(s) : '0;
    end
    cyc_shift #(.N(Z), .W(1), .SRC2(1'b0), .PIPE(0)) u_rot (
      .clk, .rst_n, .valid_i (upd), .d_i (col_i), .d2_i ('0), .sel2_i (1'b0), .sh_i (sh),
      .valid_o (), .q_o (rot[k]));
  end

  for (genvar r = 0; r < MB; r++) begin : g_row
    always_ff @(posedge clk)
      if (upd && int'(grp) == r / NR)
        lam_q[r] <= ((col_c_i == '0) ? '0 : lam_q[r]) ^ (ren[r % NR] ? rot[r % NR] : '0);
  end

  // ---- parity network
  logic [Z-1:0] p0, pk [MB];
  always_comb begin
    p0 = '0;
    for (int r = 0; r < MB; r++) p0 ^= lam_q[r];
    pk[0] = p0;
    for (int k = 1; k < MB; k++)
      pk[k] = ((k == 1) ? '0 : pk[k-1]) ^ lam_q[k-1] ^ ((SHIFT[k-1][NI] >= 0) ? rotc(p0, SHIFT[k-1][NI]) : '0);
  end
  for (genvar k = 0; k < MB; k++) begin : g_p
    assign p_o[k*Z +: Z] = pk[k];
  end

`ifndef SYNTHESIS
  logic chk_q;
  always @(posedge clk) chk_q <= rst_n === 1'b1 && last_o === 1'b1;
  always @(posedge clk)
    if (rst_n === 1'b1 && chk_q) begin
      automatic logic [Z-1:0] res = lam_q[MB-1] ^ pk[MB-1] ^
                                    ((SHIFT[MB-1][NI] >= 0) ? rotc(p0, SHIFT[MB-1][NI]) : '0);
      if (res !== '0) $error("ENC_LASTROW enc_acc %m: last base row not satisfied (%h)", res);
    end
`endif

endmodule
