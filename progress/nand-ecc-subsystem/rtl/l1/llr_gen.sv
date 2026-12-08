// llr_gen: IP2 input unpack and LLR table (L1), docs/spec/ip2_arch.md, hierarchy.md 3.3. Sits in front of llr_load
// in the IP1 top; every input format of the call passes through it.
//
// Input stream (valid/ready): 64-bit DDR beats of the current format fmt_i (FLAGS.fmt, fixed during a call):
//   fmt 0  int8 LLR       8 cells per beat, cell l = in_data_i[8l +: 8]                  (passed through)
//   fmt 1  read region   16 cells per beat, cell l = in_data_i[4l +: 4], LLR = lut[r]    (numeric.md 5, lut[reg])
//   fmt 2  grid region   10 cells per beat, cell l = in_data_i[6l +: 6], LLR = lut[q]    (full[q]); [63:60] ignored
// A codeword is N = NB * Z cells and starts on a beat: ceil(N / K) beats, the unused lanes of the last beat are
// ignored. LUT values (lut_i, entry i = lut_i[i*W_CH +: W_CH], two's complement) are sign-extended to int8.
// Output stream (valid/ready): beats of LPB int8 lanes (lane i = out_data_o[8i +: 8]) in cell order, no gaps
// between codewords (N is a multiple of LPB, so an output beat never spans two codewords). This is the input of
// llr_load (parameter LPB there), which saturates, assembles columns and owns the half credit.
// Gearbox: buf_q holds n lanes (lane 0 = oldest). Output valid = n >= LPB, data = lanes 0 .. LPB-1 of buf_q
// (registered). n_a = n - (output handshake ? LPB : 0); input ready = n_a < LPB (combinational on out_ready_i;
// llr_load's in_ready_o depends on its own state only); an accepted beat's kv valid lanes go to lanes n_a ...
// All lane counts (N, K, kv, LPB) are even, so the buffer is kept in lane pairs: n_q counts pairs, insertion
// positions are 0 .. LPB/2 - 1 pairs. Largest n: LPB - 2 + 16 lanes (BL = LPB + 14).
// Latency: a lane accepted in cycle t can leave in the output beat of cycle t + 1.
// Reset: control (rem_q, n_q) only; buf_q is datapath (enable only, meaningful below n_q).
// Simulation-only check (tag first): LG_FMT fmt_i changed inside a codeword, or a beat accepted with fmt 3.
module llr_gen #(
  parameter  int Z    = ldpc_code_pkg::Z,    // lifting size (N = NB * Z cells per codeword)
  parameter  int NB   = ldpc_code_pkg::NB,   // block columns
  parameter  int W_CH = ldpc_pkg::W_CH,      // LUT entry width 2..8
  parameter  int LPB  = (Z % 16 == 0) ? 16 : 8,  // output int8 lanes per beat: 8 or 16, Z % LPB == 0
  localparam int NLUT = 64
) (
  input  logic                 clk,
  input  logic                 rst_n,
  input  logic [1:0]           fmt_i,          // 0 int8, 1 region 4 bit, 2 grid 6 bit (3 illegal)
  input  logic [NLUT*W_CH-1:0] lut_i,          // LLR table
  // DDR beat stream (from axi_rd_eng)
  input  logic                 in_valid_i,
  output logic                 in_ready_o,
  input  logic [63:0]          in_data_i,
  // int8 lane stream (to llr_load)
  output logic                 out_valid_o,
  input  logic                 out_ready_i,
  output logic [LPB*8-1:0]     out_data_o
);
  localparam int N   = NB * Z;
  localparam int RW  = $clog2(N + 1);
  localparam int BL  = LPB + 14;            // buffer lanes
  localparam int NP  = BL / 2;              // buffer pairs
  localparam int PW  = $clog2(NP + 1);
  localparam int LP  = LPB / 2;             // pairs per output beat

  // ---- elaboration checks
  if (LPB != 8 && LPB != 16) $error("llr_gen: LPB=%0d must be 8 or 16", LPB);
  if (Z < 8 || Z % LPB != 0) $error("llr_gen: Z=%0d must be a multiple of LPB=%0d", Z, LPB);
  if (NB < 2) $error("llr_gen: NB=%0d must be >= 2", NB);
  if (W_CH < 2 || W_CH > 8) $error("llr_gen: W_CH=%0d must be 2..8", W_CH);

  // ---- unpack and table: up to 16 int8 lanes of the input beat
  logic [15:0][7:0] v;
  for (genvar l = 0; l < 16; l++) begin : g_lane
    logic [5:0]      idx;
    logic [W_CH-1:0] e;
    if (l < 10) begin : g_g
      assign idx = (fmt_i == 2'd2) ? in_data_i[6*l +: 6] : {2'b00, in_data_i[4*l +: 4]};
    end else begin : g_r
      assign idx = {2'b00, in_data_i[4*l +: 4]};
    end
    assign e = lut_i[32'(idx) * W_CH +: W_CH];
    if (l < 8) begin : g_b
      assign v[l] = (fmt_i == 2'd0) ? in_data_i[8*l +: 8] : 8'(signed'(e));
    end else begin : g_n
      assign v[l] = 8'(signed'(e));
    end
  end

  // ---- cells of this beat
  logic [RW-1:0] rem_q;            // cells left in the current codeword
  logic [4:0]    k, kv;            // cells per beat of the format, valid cells of this beat
  always_comb begin
    case (fmt_i)
      2'd1:    k = 5'd16;
      2'd2:    k = 5'd10;
      default: k = 5'd8;
    endcase
    kv = (rem_q < RW'(k)) ? 5'(rem_q) : k;
  end

  // ---- gearbox (lane pairs)
  logic [NP-1:0][15:0] buf_q, buf_s, buf_d;
  logic [PW-1:0]       n_q, n_a;
  logic                out_hs, in_hs;

  assign out_valid_o = 32'(n_q) >= LP;
  assign out_hs      = out_valid_o && out_ready_i;
  assign n_a         = out_hs ? n_q - PW'(LP) : n_q;
  assign in_ready_o  = 32'(n_a) < LP;
  assign in_hs       = in_valid_i && in_ready_o;
  assign out_data_o  = (LPB * 8)'(buf_q);

  always_comb begin
    buf_s = out_hs ? (NP * 16)'(buf_q >> (LPB * 8)) : buf_q;
    buf_d = buf_s;
    for (int p = 0; p < 8; p++)
      if (in_hs && 2 * p < 32'(kv)) buf_d[32'(n_a) + p] = {v[2*p+1], v[2*p]};
  end

  always_ff @(posedge clk)
    if (in_hs || out_hs) buf_q <= buf_d;

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      rem_q <= RW'(N);
      n_q   <= '0;
    end else begin
      n_q <= n_a + (in_hs ? PW'(kv[4:1]) : PW'(0));
      if (in_hs) rem_q <= (rem_q == RW'(kv)) ? RW'(N) : rem_q - RW'(kv);
    end

`ifndef SYNTHESIS
  logic [1:0] fmt_p;
  always @(posedge clk) begin
    if (rst_n === 1'b1) begin
      if (fmt_i !== fmt_p && (rem_q != RW'(N) || n_q != '0))
        $error("LG_FMT llr_gen %m: fmt_i changed from %0d to %0d inside a codeword", fmt_p, fmt_i);
      if (in_hs === 1'b1 && fmt_i == 2'd3)
        $error("LG_FMT llr_gen %m: beat accepted with fmt 3");
    end
    fmt_p <= fmt_i;
  end
`endif

endmodule
