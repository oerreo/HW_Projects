// cnu_array: P check node lanes (cnu_lane) with a common control broadcast, phase 1 of the layered
// min-sum update for one block column per cycle (docs/spec/hierarchy.md 3.3, ip1_arch.md 2, 6.2).
// Golden: g_decode_trace -> g_tr_layer / g_tr_lane (LI, ROLD, Q), g_tr_cn (f1, f2, idx, sgn), g_tr_par (par),
// with the edge order of the layer set to the RTL ROM read order (g_cfg_order), so idx is bit-exact.
//
// Lane i (= check i of the layer for P = Z; check g + D*i of check set g for P < Z, D = Z / P):
//   a_i [i*W_A +: W_A], rold_i [i*W_M +: W_M]                       inputs of the edge
//   q_o [i*W_QE +: W_QE] = {ha, d},  d = a - R_old (W_A+1 bit), ha = a < 0  (Q ring entry), LAT_D after valid_i
//   res_f1_o / res_f2_o [i*(W_M-1) +: W_M-1], res_idx_o [i*IDX_W +: IDX_W], res_sgn_o [i], res_par_o [i]
//                                                                    result register F of the lane
// Common (one control for all lanes): valid_i, first_i, last_i, mask_i, slot_i. dv_o and res_valid_o are
// the lane 0 control outputs (all lanes get the same control and have identical valid pipelines).
// par_any_o = OR of res_par_o (ET-B: a check of the unit had par 1), valid with res_valid_o and held like F.
// Latency: LAT_D = 1 (edge -> dv_o, q_o), LAT_RES = 2 (edge with last_i -> res_valid_o pulse), as cnu_lane.
// No backpressure (fixed latency, the scheduler drives every stage). Reset: as cnu_lane (control only).
module cnu_array
#(
  parameter int P       = 128,
  parameter int W_A     = ldpc_pkg::W_A,
  parameter int W_M     = ldpc_pkg::W_M,
  parameter int IDX_W   = ldpc_pkg::IDX_W,
  parameter int NMS_NUM = ldpc_pkg::NMS_NUM
) (
  input  logic                    clk,
  input  logic                    rst_n,
  // common control of the edge (one block column)
  input  logic                    valid_i,
  input  logic                    first_i,   // first edge of the unit
  input  logic                    last_i,    // last edge of the unit
  input  logic                    mask_i,    // R_old = 0 (iteration 1)
  input  logic [IDX_W-1:0]        slot_i,    // read slot of the column (min1 position code)
  // lane data
  input  logic [P*W_A-1:0]        a_i,       // lane i: APP through the read shifter (signed)
  input  logic [P*W_M-1:0]        rold_i,    // lane i: stored R of the edge (signed)
  // per edge, LAT_D after valid_i
  output logic                    dv_o,
  output logic [P*(W_A+2)-1:0]    q_o,       // lane i: {ha, d}
  // per unit, LAT_RES after last_i (F registers, held until the next res_valid_o)
  output logic                    res_valid_o,
  output logic [P*(W_M-1)-1:0]    res_f1_o,
  output logic [P*(W_M-1)-1:0]    res_f2_o,
  output logic [P*IDX_W-1:0]      res_idx_o,
  output logic [P-1:0]            res_sgn_o,
  output logic [P-1:0]            res_par_o,
  output logic                    par_any_o
);
  localparam int W_QE    = W_A + 2;
  localparam int W_F     = W_M - 1;
  localparam int LAT_D   = 1;
  localparam int LAT_RES = 2;

  if (P < 1) $error("cnu_array: P=%0d must be >= 1", P);

  logic [P-1:0] dv, rv;

  for (genvar i = 0; i < P; i++) begin : g_lane
    logic signed [W_A:0] d;
    logic                ha;
    cnu_lane #(.W_A(W_A), .W_M(W_M), .IDX_W(IDX_W), .NMS_NUM(NMS_NUM)) u_lane (
      .clk, .rst_n,
      .valid_i, .first_i, .last_i, .mask_i,
      .a_i    (a_i[i*W_A +: W_A]),
      .rold_i (rold_i[i*W_M +: W_M]),
      .slot_i,
      .dv_o        (dv[i]),
      .d_o         (d),
      .ha_o        (ha),
      .res_valid_o (rv[i]),
      .f1_o        (res_f1_o[i*W_F +: W_F]),
      .f2_o        (res_f2_o[i*W_F +: W_F]),
      .idx_o       (res_idx_o[i*IDX_W +: IDX_W]),
      .sgn_o       (res_sgn_o[i]),
      .par_o       (res_par_o[i]));
    assign q_o[i*W_QE +: W_QE] = {ha, d};
  end

  assign dv_o        = dv[0];
  assign res_valid_o = rv[0];
  assign par_any_o   = |res_par_o;

  // lanes 1..P-1 carry the same valid pipeline as lane 0 (same control inputs)
  if (P > 1) begin : g_unused_v
    logic unused_v;
    assign unused_v = ^{dv[P-1:1], rv[P-1:1]};
  end

endmodule
