// vnu_lane: variable node update of one lane, phase 2 of the layered min-sum update (docs/spec/hierarchy.md
// 3.2, ip1_arch.md 2, 6.2; numeric.md 4.2, 4.4). Golden: g_rsel (R of the edge) and g_app_upd (APP rule)
// (tb/dpi gd_rsel, gd_app_upd).
//
// P2 register (loaded by load_i from the CNU result register F, datapath, no reset): f1, f2, idx, sgn.
// A valid_i in the same cycle as load_i still uses the old P2 contents (register semantics).
// Per edge (valid_i), d = a - R_old of the edge (Q ring entry), ha = (a < 0), rpos = read slot of the edge:
//   sq    = d < 0                                   (= Q < 0)
//   m     = (rpos_i == idx) ? f2 : f1
//   rnew  = (sgn ^ sq) ? -m : m                     W_M bit
//   AUPD 1 (EXACT): app = sat(d + rnew, AMAX)       AMAX = 2^(W_A-1) - 1
//   AUPD 0 (SAT):   app = sat(sat(d, MMAX) + rnew, AMAX)
//   h     = app < 0,  dlt = h ^ ha
// Outputs are registered: LATENCY = 1 cycle after valid_i (APP, R and hard RAM write data).
// No backpressure (fixed latency, the scheduler drives every stage).
// Reset: valid_o only; the output data and P2 registers are datapath registers loaded with their enable.
module vnu_lane
#(
  parameter int W_A   = ldpc_pkg::W_A,
  parameter int W_M   = ldpc_pkg::W_M,
  parameter int IDX_W = ldpc_pkg::IDX_W,
  parameter bit AUPD  = ldpc_pkg::AUPD
) (
  input  logic                    clk,
  input  logic                    rst_n,
  // P2 load (CNU result of the layer)
  input  logic                    load_i,
  input  logic [W_M-2:0]          f1_i,
  input  logic [W_M-2:0]          f2_i,
  input  logic [IDX_W-1:0]        idx_i,
  input  logic                    sgn_i,
  // edge
  input  logic                    valid_i,
  input  logic signed [W_A:0]     d_i,      // a - R_old (W_A+1 bit, before saturation)
  input  logic                    ha_i,     // previous hard decision a < 0
  input  logic [IDX_W-1:0]        rpos_i,   // read slot of the edge
  // LATENCY after valid_i
  output logic                    valid_o,
  output logic signed [W_M-1:0]   rnew_o,
  output logic signed [W_A-1:0]   app_o,
  output logic                    h_o,      // app < 0
  output logic                    dlt_o     // h ^ ha
);
  localparam int LATENCY = 1;
  localparam int MMAX    = 2 ** (W_M - 1) - 1;
  localparam int AMAX    = 2 ** (W_A - 1) - 1;
  localparam int WD      = W_A + 1;          // d width
  localparam int WS      = W_A + 2;          // d + rnew

  if (W_M < 2 || W_M > W_A || W_A > 15)
    $error("vnu_lane: widths W_M=%0d W_A=%0d must satisfy 2 <= W_M <= W_A <= 15", W_M, W_A);
  if (IDX_W < 1) $error("vnu_lane: IDX_W=%0d must be >= 1", IDX_W);

  // ---- P2 register
  logic [W_M-2:0]   p_f1, p_f2;
  logic [IDX_W-1:0] p_idx;
  logic             p_sgn;
  always_ff @(posedge clk)
    if (load_i) begin
      p_f1  <= f1_i;
      p_f2  <= f2_i;
      p_idx <= idx_i;
      p_sgn <= sgn_i;
    end

  // ---- R selection
  logic                  sq;
  logic [W_M-2:0]        m;
  logic signed [W_M-1:0] rnew;
  assign sq   = d_i[WD-1];
  assign m    = (rpos_i == p_idx) ? p_f2 : p_f1;
  assign rnew = (p_sgn ^ sq) ? -$signed({1'b0, m}) : $signed({1'b0, m});

  // ---- APP update
  logic signed [WD-1:0] base;
  logic signed [WS-1:0] sum;
  logic signed [W_A-1:0] app;
  if (AUPD) begin : g_exact
    assign base = d_i;
  end else begin : g_sat
    assign base = (d_i > WD'(MMAX)) ? WD'(MMAX) : (d_i < -WD'(MMAX)) ? -WD'(MMAX) : d_i;
  end
  assign sum = WS'(base) + WS'(rnew);
  assign app = (sum > WS'(AMAX)) ? W_A'(AMAX) : (sum < -WS'(AMAX)) ? -W_A'(AMAX) : W_A'(sum);

  // ---- output register
  logic v_q;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) v_q <= 1'b0;
    else        v_q <= valid_i;
  always_ff @(posedge clk)
    if (valid_i) begin
      rnew_o <= rnew;
      app_o  <= app;
      h_o    <= app[W_A-1];
      dlt_o  <= app[W_A-1] ^ ha_i;
    end
  assign valid_o = v_q;

endmodule
