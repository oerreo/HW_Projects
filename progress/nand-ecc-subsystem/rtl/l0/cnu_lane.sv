// cnu_lane: check node unit of one lane, phase 1 of the layered min-sum update (docs/spec/hierarchy.md 3.2,
// ip1_arch.md 2, 6.2; numeric.md 4.4). One edge per cycle; a "unit" (one check) is the edges from first_i
// to last_i. Golden: g_cnu (tb/dpi gd_cnu) with the edges in input order (slot_i = position in the unit
// gives idx exactly), d = a - R_old.
//
// Per edge (valid_i):
//   rold  = mask_i ? 0 : rold_i                     (iteration 1: no stored R)
//   d     = a_i - rold                              W_A+1 bit, exact (EXACT APP rule needs it before saturation)
//   Q     = sat(d, MMAX),  mag = |Q|                MMAX = 2^(W_M-1) - 1, mag W_M-1 bit
//   first_i resets the accumulator to m1 = m2 = MMAX, idx 0, sgn 0, par 0 before this edge
//   mag <  m1:          (m2, m1, idx) = (m1, mag, slot_i)
//   m1 <= mag < m2:     m2 = mag                    (strict <: on a tie the earlier edge stays min1)
//   sgn ^= (d < 0)      (Q < 0 iff d < 0)
//   par ^= (a_i < 0)
// Outputs:
//   dv_o, d_o, ha_o     the edge's d and ha = (a_i < 0), LAT_D = 1 cycle after valid_i (Q ring entry)
//   res_valid_o         one-cycle pulse LAT_RES = 2 cycles after the edge with last_i
//   f1_o, f2_o          f(m1), f(m2), f(m) = (m * NMS_NUM) >> 4 (0 .. FMAX), idx_o, sgn_o, par_o: result
//                       register F, loaded with res_valid_o and held until the next res_valid_o
// A new unit may start in the cycle after last_i (back to back); valid_i may drop inside a unit (stall).
// No backpressure (fixed latency, the scheduler drives every stage).
// Reset: control registers (dv, last, res_valid). The accumulator, d/ha and F registers are datapath
// registers loaded with their valid (no reset); their values are meaningful only with dv_o / res_valid_o
// (F: after the first res_valid_o).
module cnu_lane
#(
  parameter int W_A     = ldpc_pkg::W_A,
  parameter int W_M     = ldpc_pkg::W_M,
  parameter int IDX_W   = ldpc_pkg::IDX_W,
  parameter int NMS_NUM = ldpc_pkg::NMS_NUM
) (
  input  logic                    clk,
  input  logic                    rst_n,
  // edge input
  input  logic                    valid_i,
  input  logic                    first_i,   // first edge of the unit
  input  logic                    last_i,    // last edge of the unit
  input  logic                    mask_i,    // R_old = 0
  input  logic signed [W_A-1:0]   a_i,       // APP read through the shifter, |a| <= 2^(W_A-1) - 1
  input  logic signed [W_M-1:0]   rold_i,    // stored R of the edge
  input  logic [IDX_W-1:0]        slot_i,    // read slot of the edge (min1 position code)
  // per edge, LAT_D after valid_i
  output logic                    dv_o,
  output logic signed [W_A:0]     d_o,       // a - R_old (W_A+1 bit)
  output logic                    ha_o,      // a < 0
  // per unit, LAT_RES after last_i (F register)
  output logic                    res_valid_o,
  output logic [W_M-2:0]          f1_o,
  output logic [W_M-2:0]          f2_o,
  output logic [IDX_W-1:0]        idx_o,
  output logic                    sgn_o,
  output logic                    par_o
);
  localparam int LAT_D   = 1;
  localparam int LAT_RES = 2;
  localparam int MMAX    = 2 ** (W_M - 1) - 1;
  localparam int WG      = W_M - 1;          // magnitude width
  localparam int WD      = W_A + 1;          // d width

  if (W_M < 2 || W_M > W_A || W_A > 15)
    $error("cnu_lane: widths W_M=%0d W_A=%0d must satisfy 2 <= W_M <= W_A <= 15", W_M, W_A);
  if (NMS_NUM < 1 || NMS_NUM > 16) $error("cnu_lane: NMS_NUM=%0d must be 1..16", NMS_NUM);
  if (IDX_W < 1) $error("cnu_lane: IDX_W=%0d must be >= 1", IDX_W);

  // ---- edge arithmetic
  logic signed [WD-1:0] rold_e, d;
  logic        [WD-1:0] absd;
  logic        [WG-1:0] mag;
  assign rold_e = mask_i ? '0 : WD'(rold_i);
  assign d      = WD'(a_i) - rold_e;
  assign absd   = d[WD-1] ? WD'(-d) : WD'(d);
  assign mag    = (absd > WD'(MMAX)) ? WG'(MMAX) : WG'(absd);

  // ---- accumulator (datapath, loaded with valid_i)
  logic [WG-1:0]    m1_q, m2_q, m1_c, m2_c, m1_d, m2_d;
  logic [IDX_W-1:0] id_q, id_c, id_d;
  logic             sg_q, sg_c, pr_q, pr_c;
  assign m1_c = first_i ? WG'(MMAX) : m1_q;
  assign m2_c = first_i ? WG'(MMAX) : m2_q;
  assign id_c = first_i ? '0 : id_q;
  assign sg_c = first_i ? 1'b0 : sg_q;
  assign pr_c = first_i ? 1'b0 : pr_q;
  always_comb begin
    m1_d = m1_c;
    m2_d = m2_c;
    id_d = id_c;
    if (mag < m1_c) begin
      m2_d = m1_c;
      m1_d = mag;
      id_d = slot_i;
    end else if (mag < m2_c) begin
      m2_d = mag;
    end
  end
  always_ff @(posedge clk)
    if (valid_i) begin
      m1_q <= m1_d;
      m2_q <= m2_d;
      id_q <= id_d;
      sg_q <= sg_c ^ d[WD-1];
      pr_q <= pr_c ^ a_i[W_A-1];
      d_o  <= d;
      ha_o <= a_i[W_A-1];
    end

  // ---- control
  logic last_q, res_q, dv_q;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      dv_q   <= 1'b0;
      last_q <= 1'b0;
      res_q  <= 1'b0;
    end else begin
      dv_q   <= valid_i;
      last_q <= valid_i & last_i;
      res_q  <= last_q;
    end
  assign dv_o        = dv_q;
  assign res_valid_o = res_q;

  // ---- normalisation f(m) = (m * NMS_NUM) >> 4 and result register F
  function automatic logic [WG-1:0] corr(input logic [WG-1:0] m);
    logic [WG+4:0] p;
    p = (WG + 5)'(m) * (WG + 5)'(NMS_NUM);
    return WG'(p >> 4);
  endfunction
  always_ff @(posedge clk)
    if (last_q) begin
      f1_o  <= corr(m1_q);
      f2_o  <= corr(m2_q);
      idx_o <= id_q;
      sgn_o <= sg_q;
      par_o <= pr_q;
    end

endmodule
