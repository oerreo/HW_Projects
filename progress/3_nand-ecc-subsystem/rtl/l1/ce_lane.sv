// ce_lane: one channel-emulator lane, cell (bit, r1, u) -> grid region q (L1), docs/spec/ip5_arch.md 3.4;
// numeric.md 3.2 (golden g_ch_q, model/src/sense.c chan_sample):
//   s = state_of[bit][ob ? r1 >> (32 - ob) : 0]                         (ce_state)
//   q = #{ j in 0 .. npt-1 : u >= T[s][j] }                              (0 .. npt)
// computed by a 6-step binary search over the table of the lane (ce_tmem): with A[j] = T[s][j] for j < npt and
// A[j] = +inf for j >= npt, q starts at 0 and stage k = 0 .. 5 probes j = q + 2^(5-k) - 1 and adds 2^(5-k) when
// j < npt and u >= A[j]. Equal to the count whenever T[s][0 .. npt-1] is non-decreasing (numeric.md 3.2; the C tables
// are CDF values on an increasing grid). A non-monotone table gives a different q (caller's responsibility).
//
// Pipeline (one cell per cycle, no stall; LATENCY = 7):
//   cycle c      in_v_i: s from ce_state; read memory 0 at {s}
//   cycle c + k  (k = 1 .. 5) compare u with the word of memory k-1 -> bit 5-k+1 of q; read memory k at {s, q bits}
//   cycle c + 6  compare with the word of memory 5 -> bit 0; q registered
//   cycle c + 7  q_v_o, q_o
// Table write port (tw_*) and cfg_* are quasi-static: change them only while no cell is in the lane (the core
// guarantees this; ce_lane does not check it).
// Reset: control (valid pipeline). u, s and partial q registers are datapath (enable only).
// Simulation-only checks (tag first): CE_X X on in_v_i after reset; CE_OB cfg_ob_i = 3 (reserved) with a cell.
module ce_lane (
  input  logic        clk,
  input  logic        rst_n,
  // configuration (static while cells are in the lane)
  input  logic [5:0]  cfg_npt_i,     // grid points 0 .. 63
  input  logic [1:0]  cfg_ob_i,      // other-page bits 0 .. 2
  input  logic [23:0] cfg_sof_i,     // state_of table (ce_state)
  // table write
  input  logic        tw_en_i,
  input  logic [2:0]  tw_s_i,
  input  logic [5:0]  tw_j_i,
  input  logic [31:0] tw_d_i,
  // cell
  input  logic        in_v_i,
  input  logic        bit_i,
  input  logic [31:0] r1_i,
  input  logic [31:0] u_i,
  // grid region
  output logic        q_v_o,
  output logic [5:0]  q_o
);
  localparam int LATENCY = 7;

  logic [2:0]  s0;
  ce_state u_st (.bit_i, .r1_top_i (r1_i[31:30]), .ob_i (cfg_ob_i), .sof_i (cfg_sof_i), .s_o (s0));

  // stage registers: index k = 1 .. 6 hold the cell that read memory k-1 in the previous cycle
  logic [6:1]  v_q;
  logic [31:0] u_q [1:6];
  logic [2:0]  s_q [1:6];
  logic [5:0]  q_q [1:6];          // bits decided before stage k-1 (q_q[k][5:7-k]), lower bits 0
  logic [5:0]  re;
  logic [17:0]  rs;
  logic [35:0]  rm;
  logic [191:0] rd;
  logic [5:0]  qn [1:6];           // q_q[k] with the bit of stage k-1 decided
  logic        qv_q;
  logic [5:0]  qo_q;

  // memory k read: stage 0 from the input, stage k >= 1 from register k
  assign re[0] = in_v_i;
  assign rs[2:0] = s0;
  assign rm[5:0] = '0;
  for (genvar k = 1; k < 6; k++) begin : g_rd
    assign re[k] = v_q[k];
    assign rs[3 * k +: 3] = s_q[k];
    assign rm[6 * k +: 6] = qn[k] >> (6 - k);
  end

  // decision of stage k-1 in register k: probe j = q + 2^(6-k) - 1
  for (genvar k = 1; k <= 6; k++) begin : g_cmp
    localparam logic [5:0] STEP = 6'(1 << (6 - k));
    logic [5:0] j;
    logic       take;
    assign j    = q_q[k] + STEP - 6'd1;
    assign take = (j < cfg_npt_i) && (u_q[k] >= rd[32 * (k - 1) +: 32]);
    assign qn[k] = take ? q_q[k] + STEP : q_q[k];
  end

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      v_q  <= '0;
      qv_q <= 1'b0;
    end else begin
      v_q  <= {v_q[5:1], in_v_i};
      qv_q <= v_q[6];
    end

  always_ff @(posedge clk) begin
    if (in_v_i) begin
      u_q[1] <= u_i;
      s_q[1] <= s0;
      q_q[1] <= '0;
    end
    for (int k = 2; k <= 6; k++)
      if (v_q[k - 1]) begin
        u_q[k] <= u_q[k - 1];
        s_q[k] <= s_q[k - 1];
        q_q[k] <= qn[k - 1];
      end
    if (v_q[6]) qo_q <= qn[6];
  end

  ce_tmem #(.NS(8)) u_tm (
    .clk, .rst_n, .we_i (tw_en_i), .ws_i (tw_s_i), .wj_i (tw_j_i), .wd_i (tw_d_i),
    .re_i (re), .rs_i (rs), .rm_i (rm), .rd_o (rd));

  assign q_v_o = qv_q;
  assign q_o   = qo_q;

`ifndef SYNTHESIS
  always @(posedge clk)
    if (rst_n === 1'b1) begin
      if ($isunknown(in_v_i)) $error("CE_X ce_lane %m: X on in_v_i");
      else if (in_v_i && cfg_ob_i === 2'd3) $error("CE_OB ce_lane %m: cfg_ob_i = 3 is reserved");
    end
`endif

endmodule
