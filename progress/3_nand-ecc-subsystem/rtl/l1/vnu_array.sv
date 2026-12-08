// vnu_array: P variable node lanes (vnu_lane) with a common control broadcast, phase 2 of the layered
// min-sum update for one block column per cycle (docs/spec/hierarchy.md 3.3, ip1_arch.md 2, 6.2).
// Golden: g_decode_trace -> g_tr_layer / g_tr_lane (RNEW, LO) for the column written in that cycle, with the
// P2 contents = g_tr_cn of the layer and the Q ring entry {ha, d} = {LI < 0, LI - ROLD} of the read slot rpos.
//
// Lane i (= check i of the layer for P = Z; check g + D*i of check set g for P < Z, D = Z / P):
//   f1_i / f2_i [i*(W_M-1) +: W_M-1], idx_i [i*IDX_W +: IDX_W], sgn_i [i]   P2 load data (CNU result F)
//   q_i [i*W_QE +: W_QE] = {ha, d}                                          Q ring entry of the edge
//   rnew_o [i*W_M +: W_M], app_o [i*W_A +: W_A], h_o [i], dlt_o [i]          LATENCY after valid_i
// Common: load_i (P2 <- F of all lanes), valid_i, rpos_i (read slot of the written column, the same for every
// lane). A valid_i in the same cycle as load_i uses the old P2 contents (register semantics, as vnu_lane).
// valid_o is the lane 0 valid (all lanes get the same control). LATENCY = 1.
// No backpressure (fixed latency, the scheduler drives every stage). Reset: as vnu_lane (valid only).
module vnu_array
#(
  parameter int P     = 128,
  parameter int W_A   = ldpc_pkg::W_A,
  parameter int W_M   = ldpc_pkg::W_M,
  parameter int IDX_W = ldpc_pkg::IDX_W,
  parameter bit AUPD  = ldpc_pkg::AUPD
) (
  input  logic                    clk,
  input  logic                    rst_n,
  // P2 load (CNU result registers of the unit)
  input  logic                    load_i,
  input  logic [P*(W_M-1)-1:0]    f1_i,
  input  logic [P*(W_M-1)-1:0]    f2_i,
  input  logic [P*IDX_W-1:0]      idx_i,
  input  logic [P-1:0]            sgn_i,
  // edge (one block column)
  input  logic                    valid_i,
  input  logic [P*(W_A+2)-1:0]    q_i,      // lane i: {ha, d}
  input  logic [IDX_W-1:0]        rpos_i,   // read slot of the column
  // LATENCY after valid_i
  output logic                    valid_o,
  output logic [P*W_M-1:0]        rnew_o,   // lane i: R_new (signed)
  output logic [P*W_A-1:0]        app_o,    // lane i: APP (signed)
  output logic [P-1:0]            h_o,      // lane i: app < 0
  output logic [P-1:0]            dlt_o     // lane i: h ^ ha
);
  localparam int W_QE    = W_A + 2;
  localparam int W_F     = W_M - 1;
  localparam int LATENCY = 1;

  if (P < 1) $error("vnu_array: P=%0d must be >= 1", P);

  logic [P-1:0] v;

  for (genvar i = 0; i < P; i++) begin : g_lane
    vnu_lane #(.W_A(W_A), .W_M(W_M), .IDX_W(IDX_W), .AUPD(AUPD)) u_lane (
      .clk, .rst_n,
      .load_i,
      .f1_i    (f1_i[i*W_F +: W_F]),
      .f2_i    (f2_i[i*W_F +: W_F]),
      .idx_i   (idx_i[i*IDX_W +: IDX_W]),
      .sgn_i   (sgn_i[i]),
      .valid_i,
      .d_i     (q_i[i*W_QE +: W_A+1]),
      .ha_i    (q_i[i*W_QE + W_A + 1]),
      .rpos_i,
      .valid_o (v[i]),
      .rnew_o  (rnew_o[i*W_M +: W_M]),
      .app_o   (app_o[i*W_A +: W_A]),
      .h_o     (h_o[i]),
      .dlt_o   (dlt_o[i]));
  end

  assign valid_o = v[0];

  if (P > 1) begin : g_unused_v
    logic unused_v;
    assign unused_v = ^v[P-1:1];
  end

endmodule
