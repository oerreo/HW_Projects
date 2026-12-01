// cyc_shift: N-lane cyclic shifter (barrel rotator), log2(N) stages, optional 2:1 source select in front
// (docs/spec/hierarchy.md 3.2, ip1_arch.md 5.1, 5.2). Golden: g_shift_fwd(Z = N, s) (tb/dpi gd_shift_fwd).
//
//   q_o lane i = src lane (i + sh_i) mod N,   lane i = bits [i*W +: W],   src = (SRC2 && sel2_i) ? d2_i : d_i
//
// Stage k (k = 0 .. LZ-1) rotates by 2^k lanes when sh_i[k] is 1 (one mux2 level per stage).
// Pipeline (PIPE, LATENCY = PIPE):
//   PIPE 0  combinational, valid_o = valid_i
//   PIPE 1  output register after the last stage (core read shifter with SH_PIPE 1: RAM data -> source
//           select + LZ stages -> register)
//   PIPE 2  plus a register after stage MID-1 (MID = ceil(LZ/2)); the shift bits of the later stages are
//           carried in that register
// No backpressure: an input with valid_i appears LATENCY cycles later with valid_o (fixed latency).
// Reset: only the valid pipeline; data registers load with their valid (enable) and are not reset; q_o is
// meaningful only while valid_o is 1.
// Uses: core read shifter (N = P, W = W_A, SRC2 1, PIPE = SH_PIPE), write inverse rotator for P < Z, et_unit
// syndrome rotators and out_pack unload rotator (N = Z, W = 1).
module cyc_shift #(
  parameter int N    = 128,
  parameter int W    = 8,
  parameter bit SRC2 = 1'b0,
  parameter int PIPE = 1
) (
  input  logic                             clk,
  input  logic                             rst_n,
  input  logic                             valid_i,
  input  logic [N*W-1:0]                   d_i,
  input  logic [N*W-1:0]                   d2_i,     // second source (SRC2 = 1 only, else ignored)
  input  logic                             sel2_i,   // 1: rotate d2_i (SRC2 = 1 only, else ignored)
  input  logic [(N>1?$clog2(N):1)-1:0]     sh_i,     // rotation amount 0 .. N-1
  output logic                             valid_o,
  output logic [N*W-1:0]                   q_o
);
  localparam int LZ      = (N > 1) ? $clog2(N) : 1;
  localparam int LATENCY = PIPE;
  localparam int MID     = (LZ + 1) / 2;   // stages before the middle register (PIPE 2)
  localparam int NW      = N * W;

  if (N < 2 || (1 << LZ) != N) $error("cyc_shift: N=%0d must be a power of two >= 2", N);
  if (W < 1) $error("cyc_shift: W=%0d must be >= 1", W);
  if (PIPE < 0 || PIPE > 2) $error("cyc_shift: PIPE=%0d must be 0..2", PIPE);

  // rotate the lane vector by 2^k lanes: result lane i = x lane (i + 2^k) mod N
  function automatic logic [NW-1:0] rot(input logic [NW-1:0] x, input int k);
    return (x >> ((1 << k) * W)) | (x << (NW - (1 << k) * W));
  endfunction

  // ---- source select
  logic [NW-1:0] src;
  if (SRC2) begin : g_src2
    assign src = sel2_i ? d2_i : d_i;
  end else begin : g_src1
    assign src = d_i;
    logic unused_src;
    assign unused_src = ^{d2_i, sel2_i};
  end

  // ---- stages 0 .. MID-1
  logic [NW-1:0] s1 [MID+1];
  assign s1[0] = src;
  for (genvar k = 0; k < MID; k++) begin : g_st1
    assign s1[k+1] = sh_i[k] ? rot(s1[k], k) : s1[k];
  end

  // ---- middle register (PIPE 2)
  logic          m_v;
  logic [NW-1:0] m_d;
  logic [LZ-1:0] m_sh;
  if (PIPE == 2) begin : g_mid
    logic          v_q;
    logic [NW-1:0] d_q;
    logic [LZ-1:0] sh_q;
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) v_q <= 1'b0;
      else        v_q <= valid_i;
    always_ff @(posedge clk)
      if (valid_i) begin
        d_q  <= s1[MID];
        sh_q <= sh_i;
      end
    assign m_v  = v_q;
    assign m_d  = d_q;
    assign m_sh = sh_q;
  end else begin : g_nomid
    assign m_v  = valid_i;
    assign m_d  = s1[MID];
    assign m_sh = sh_i;
  end

  // ---- stages MID .. LZ-1
  logic [NW-1:0] s2 [LZ-MID+1];
  assign s2[0] = m_d;
  for (genvar k = MID; k < LZ; k++) begin : g_st2
    assign s2[k-MID+1] = m_sh[k] ? rot(s2[k-MID], k) : s2[k-MID];
  end

  // ---- output register (PIPE >= 1)
  if (PIPE >= 1) begin : g_out
    logic          v_q;
    logic [NW-1:0] q_q;
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) v_q <= 1'b0;
      else        v_q <= m_v;
    always_ff @(posedge clk)
      if (m_v) q_q <= s2[LZ-MID];
    assign valid_o = v_q;
    assign q_o     = q_q;
  end else begin : g_comb
    assign valid_o = m_v;
    assign q_o     = s2[LZ-MID];
  end

  // m_sh low bits are consumed before the middle register (PIPE 2) and unused afterwards
  if (MID > 0) begin : g_unused_sh
    logic unused_msh;
    assign unused_msh = ^m_sh[MID-1:0];
  end

endmodule
