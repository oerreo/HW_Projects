// ldpc_dec_core: IP1 decoder core (L2), docs/spec/hierarchy.md 3.4, ip1_arch.md 3..7. Local interfaces only
// (no AXI): LLR buffer write port with a half credit, hard RAM read port with a half credit, per-codeword result.
// Instances and wiring of the verified lower modules plus the result control of this level:
//   dec_ctrl (+ dec_rom inside)  schedule: every RAM address and every stage control at fixed offsets
//   ram_sdp x 5                  u_llr (2 halves), u_app, u_r, u_q (Q ring), u_hd (2 halves); RD_LAT 1, read-first
//   cyc_shift (read)             N = P, W = W_A, SRC2 (d2 = LLR buffer word, sign-extended), PIPE = SH_PIPE
//   cnu_array, vnu_array         phase 1 / phase 2 lanes
//   cyc_shift (write, P < Z)     inverse rotation of {h, APP} of the written word (PIPE 0); P = Z: none
//   et_unit                      ET-A syndrome, ET-B flags, hchg, nunsat
//
// Lane u = check u (P = Z) or check g + D*u of check set g (P < Z, D = Z / P). Storage (ip1_arch.md 5.1, 5.3):
//   P = Z  APP / hard column c kept in the lane order of the layer that wrote it last (relative shift);
//          LLR buffer in natural order (word c, lane i = variable c*Z + i)
//   P < Z  APP / hard / LLR in natural order, D strided words per column: word c*D + b, lane u = variable
//          c*Z + b + D*u; reads rotate, writes inverse-rotate (dec_ctrl wsh_o = k, rotator amount (P - k) mod P)
//   halves of u_llr / u_hd: word h*NB*D + (column word), h = codeword parity (dec_ctrl)
//
// Pipeline (dec_ctrl header; A = SH_PIPE + 2, B = 2): read t -> RAM data t+1 -> read shifter (src select,
// SH_PIPE registers) -> cnu_array at t+A-1 with R_old delayed by SH_PIPE registers in this module ->
// {ha, d} into the Q ring at t+A. Write w: Q ring read at w-B, P2 load at w-B, vnu_array at w-1 -> APP, R,
// hard RAM writes and the et_unit write at w.
//
// Result (control of this level): at every ET decision (et_unit dec_valid_o) the candidate
//   ok = (mode = ET_NONE) ? synd_zero_o : stop_o     (mode = ET mode of the decided codeword, dec_ctrl et_mode_o)
// and hchg_o are registered; dec_ctrl's cw_done (decision + 1) stages them with cw_iters / cw_half; the
// codeword's nunsat (et_unit nunsat_valid_o, NUNSAT_LAT - ET_LAT = MB + 4 - ET_LAT cycles after the decision)
// completes the record and cw_done_o pulses the cycle after it with st_* (held until the next cw_done_o).
// So cw_done_o = final decision + MB + 5 - ET_LAT (ET_LAT <= MB + 2 keeps the nunsat after the staging).
// Configuration run_i, iter_max_i, et_mode_i is sampled by dec_ctrl at each codeword's first read.
// busy_o: a codeword started and its cw_done_o not given yet. in_wait_o / hd_wait_o: dec_ctrl.
// un_a_i -> un_sh_o: unload rotation UNL_SH of column un_a_i (dec_rom, LATENCY 1) for the output (out_pack).
// Reset: control only (sub-modules as documented there; the result valid/pending bits here). Datapath and RAM
// contents are not reset. No backpressure inside; external flow control is the two half credits.
module ldpc_dec_core
  import ldpc_code_pkg::*;
#(
  parameter  int P       = ldpc_code_pkg::Z,   // lanes: power of two dividing Z
  parameter  int QD      = ldpc_pkg::QD,       // Q ring depth (>= DC_MAX)
  parameter  int SH_PIPE = ldpc_pkg::SH_PIPE,  // read shifter registers 1..2
  parameter  int ET_LAT  = ldpc_pkg::ET_LAT,   // last write of an iteration -> ET decision, 3..min(8, MB + 2)
  parameter  int W_CH    = ldpc_pkg::W_CH,
  parameter  int W_M     = ldpc_pkg::W_M,
  parameter  int W_A     = ldpc_pkg::W_A,
  parameter  int NMS_NUM = ldpc_pkg::NMS_NUM,
  parameter  bit AUPD    = ldpc_pkg::AUPD,
  localparam int ITER_W  = ldpc_pkg::ITER_W,
  localparam int IDX_W   = ldpc_pkg::IDX_W,
  localparam int NUNSAT_W = ldpc_pkg::NUNSAT_W,
  localparam int HCHG_W  = ldpc_pkg::HCHG_W,
  localparam int D       = (P > 0 && Z % P == 0) ? Z / P : 1,
  localparam int CW      = (NB > 1) ? $clog2(NB) : 1,
  localparam int HAW     = $clog2(2 * NB * D)        // LLR buffer / hard RAM address (two halves)
) (
  input  logic                  clk,
  input  logic                  rst_n,
  // configuration (sampled at each codeword's first read)
  input  logic                  run_i,
  input  logic [ITER_W-1:0]     iter_max_i,     // 1..63 (0 is taken as 1)
  input  logic [1:0]            et_mode_i,      // ldpc_pkg::ET_NONE / ET_A / ET_B
  // LLR buffer write (loader) and credit
  input  logic                  llr_we_i,
  input  logic [HAW-1:0]        llr_waddr_i,
  input  logic [P*W_CH-1:0]     llr_wdata_i,
  input  logic                  llr_rdy_i,      // pulse: a half is loaded (halves in codeword order)
  output logic                  llr_rel_o,      // pulse: the half of the codeword in iteration 1 is released
  // hard RAM read (output) and credit
  input  logic                  hd_re_i,
  input  logic [HAW-1:0]        hd_raddr_i,
  output logic [P-1:0]          hd_rdata_o,     // RD_LAT 1
  input  logic                  hd_free_i,      // pulse: the output released a half
  input  logic [CW-1:0]         un_a_i,
  output logic [LZ-1:0]         un_sh_o,        // UNL_SH[un_a_i], LATENCY 1
  // result, one per codeword in order
  output logic                  cw_done_o,      // pulse
  output logic [ITER_W-1:0]     st_iters_o,
  output logic                  st_ok_o,
  output logic [NUNSAT_W-1:0]   st_nunsat_o,
  output logic [HCHG_W-1:0]     st_hchg_o,
  output logic                  st_half_o,      // hard RAM half holding the codeword
  // events
  output logic                  busy_o,
  output logic                  in_wait_o,      // RD_STALL source
  output logic                  hd_wait_o       // WR_STALL source
);
  localparam int A      = SH_PIPE + 2;
  localparam int PW     = (P > 1) ? $clog2(P) : 1;
  localparam int LW     = (MB > 1) ? $clog2(MB) : 1;
  localparam int LD_O   = (D > 1) ? $clog2(D) : 1;
  localparam int NOW    = $clog2(OTH + 1);
  localparam int APP_AW = (NB * D > 1) ? $clog2(NB * D) : 1;
  localparam int R_AW   = (E * D > 1) ? $clog2(E * D) : 1;
  localparam int QAW    = (QD > 1) ? $clog2(QD) : 1;
  localparam int W_QE   = W_A + 2;
  localparam int W_F    = W_M - 1;
  localparam int NUNSAT_LAT = MB + 4;                // et_unit: iter_end write -> nunsat_valid_o

  // ---- elaboration checks (the sub-modules check their own parameters)
  if (W_CH < 2 || W_CH > W_M || W_M > W_A)
    $error("ldpc_dec_core: widths W_CH=%0d W_M=%0d W_A=%0d must satisfy 2 <= W_CH <= W_M <= W_A", W_CH, W_M, W_A);
  if (ET_LAT < 3 || ET_LAT > 8 || ET_LAT > MB + 2)
    $error("ldpc_dec_core: ET_LAT=%0d must be 3..8 and <= MB + 2 = %0d", ET_LAT, MB + 2);

  // ================================================================================================
  // schedule controller
  // ================================================================================================
  logic                 llr_re, app_re, r_re, src, cnu_valid, cnu_first, cnu_last, mask, q_we, q_re, vnu_load,
                        vnu_valid, app_we, r_we, hd_we, et_w_valid, et_first, et_iter_end, et_cw_clr, et_w_it,
                        et_unit_it, et_par_first, c_done, c_half, et_dec, et_stop;
  logic [HAW-1:0]       llr_raddr, hd_waddr;
  logic [APP_AW-1:0]    app_raddr, app_waddr;
  logic [R_AW-1:0]      r_raddr, r_waddr;
  logic [PW-1:0]        sh, wsh;
  logic [IDX_W-1:0]     slot, rpos;
  logic [QAW-1:0]       q_waddr, q_raddr;
  logic [LW-1:0]        et_layer;
  logic [LD_O-1:0]      et_set;
  logic [NOW-1:0]       et_noth;
  logic [OTH*LW-1:0]    et_ol;
  logic [OTH*LZ-1:0]    et_osh;
  logic [1:0]           et_mode;
  logic [ITER_W-1:0]    c_iters;
  logic                 c_busy, c_start;

  dec_ctrl #(.P(P), .QD(QD), .SH_PIPE(SH_PIPE), .ET_LAT(ET_LAT), .ITER_W(ITER_W), .IDX_W(IDX_W)) u_ctrl (
    .clk, .rst_n,
    .run_i, .iter_max_i, .et_mode_i,
    .llr_rdy_i, .llr_rel_o, .hd_free_i,
    .llr_re_o (llr_re), .llr_raddr_o (llr_raddr), .app_re_o (app_re), .app_raddr_o (app_raddr),
    .r_re_o (r_re), .r_raddr_o (r_raddr),
    .src_o (src), .sh_o (sh),
    .cnu_valid_o (cnu_valid), .cnu_first_o (cnu_first), .cnu_last_o (cnu_last), .mask_o (mask), .slot_o (slot),
    .q_we_o (q_we), .q_waddr_o (q_waddr),
    .q_re_o (q_re), .q_raddr_o (q_raddr), .vnu_load_o (vnu_load),
    .vnu_valid_o (vnu_valid), .rpos_o (rpos),
    .app_we_o (app_we), .app_waddr_o (app_waddr), .r_we_o (r_we), .r_waddr_o (r_waddr),
    .hd_we_o (hd_we), .hd_waddr_o (hd_waddr), .wsh_o (wsh),
    .et_w_valid_o (et_w_valid), .et_layer_o (et_layer), .et_first_o (et_first), .et_noth_o (et_noth),
    .et_ol_o (et_ol), .et_osh_o (et_osh), .et_iter_end_o (et_iter_end), .et_cw_clr_o (et_cw_clr),
    .et_set_o (et_set), .et_w_it_o (et_w_it), .et_unit_it_o (et_unit_it), .et_par_first_o (et_par_first),
    .et_mode_o (et_mode), .et_dec_i (et_dec), .et_stop_i (et_stop),
    .un_a_i, .un_sh_o,
    .cw_start_o (c_start), .cw_done_o (c_done), .cw_half_o (c_half), .cw_iters_o (c_iters),
    .busy_o (c_busy), .in_wait_o, .hd_wait_o
  );

  // ================================================================================================
  // phase 1: LLR buffer / APP read, read shifter, R_old alignment, CNU, Q ring write
  // ================================================================================================
  logic [P*W_CH-1:0] llr_rdata;
  logic [P*W_A-1:0]  app_rdata, llr_ext, a_sh, app_o, app_wdata;
  logic [P*W_M-1:0]  r_rdata, rnew;

  ram_sdp #(.W(P * W_CH), .DEPTH(2 * NB * D), .RD_LAT(1)) u_llr (
    .clk, .rst_n,
    .we_i (llr_we_i), .waddr_i (llr_waddr_i), .wdata_i (llr_wdata_i),
    .re_i (llr_re), .raddr_i (llr_raddr), .rdata_o (llr_rdata));

  ram_sdp #(.W(P * W_A), .DEPTH(NB * D), .RD_LAT(1)) u_app (
    .clk, .rst_n,
    .we_i (app_we), .waddr_i (app_waddr), .wdata_i (app_wdata),
    .re_i (app_re), .raddr_i (app_raddr), .rdata_o (app_rdata));

  ram_sdp #(.W(P * W_M), .DEPTH(E * D), .RD_LAT(1)) u_r (
    .clk, .rst_n,
    .we_i (r_we), .waddr_i (r_waddr), .wdata_i (rnew),
    .re_i (r_re), .raddr_i (r_raddr), .rdata_o (r_rdata));

  // LLR word sign-extended to the APP width (second source of the read shifter)
  for (genvar i = 0; i < P; i++) begin : g_llr_ext
    assign llr_ext[i*W_A +: W_A] = W_A'($signed(llr_rdata[i*W_CH +: W_CH]));
  end

  // read valid at t+1 (RAM data); control
  logic rd_v1_q;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) rd_v1_q <= 1'b0;
    else        rd_v1_q <= r_re;

  logic sh_v;
  cyc_shift #(.N(P), .W(W_A), .SRC2(1'b1), .PIPE(SH_PIPE)) u_rsh (
    .clk, .rst_n,
    .valid_i (rd_v1_q), .d_i (app_rdata), .d2_i (llr_ext), .sel2_i (src), .sh_i (sh),
    .valid_o (sh_v), .q_o (a_sh));

  // R_old: SH_PIPE registers so that it meets the shifter output at t+A-1 (datapath, enable = read valid)
  logic             rv_q   [SH_PIPE];
  logic [P*W_M-1:0] rold_q [SH_PIPE];
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) for (int k = 0; k < SH_PIPE; k++) rv_q[k] <= 1'b0;
    else begin
      rv_q[0] <= rd_v1_q;
      for (int k = 1; k < SH_PIPE; k++) rv_q[k] <= rv_q[k-1];
    end
  always_ff @(posedge clk) begin
    if (rd_v1_q) rold_q[0] <= r_rdata;
    for (int k = 1; k < SH_PIPE; k++) if (rv_q[k-1]) rold_q[k] <= rold_q[k-1];
  end

  logic                 dv, res_valid, par_any;
  logic [P*W_QE-1:0]    q_new, q_rdata;
  logic [P*W_F-1:0]     res_f1, res_f2;
  logic [P*IDX_W-1:0]   res_idx;
  logic [P-1:0]         res_sgn, res_par;
  cnu_array #(.P(P), .W_A(W_A), .W_M(W_M), .IDX_W(IDX_W), .NMS_NUM(NMS_NUM)) u_cnu (
    .clk, .rst_n,
    .valid_i (cnu_valid), .first_i (cnu_first), .last_i (cnu_last), .mask_i (mask), .slot_i (slot),
    .a_i (a_sh), .rold_i (rold_q[SH_PIPE-1]),
    .dv_o (dv), .q_o (q_new),
    .res_valid_o (res_valid), .res_f1_o (res_f1), .res_f2_o (res_f2), .res_idx_o (res_idx),
    .res_sgn_o (res_sgn), .res_par_o (res_par), .par_any_o (par_any));

  ram_sdp #(.W(P * W_QE), .DEPTH(QD), .RD_LAT(1)) u_q (
    .clk, .rst_n,
    .we_i (q_we), .waddr_i (q_waddr), .wdata_i (q_new),
    .re_i (q_re), .raddr_i (q_raddr), .rdata_o (q_rdata));

  // ================================================================================================
  // phase 2: VNU, write (inverse) rotation, APP / R / hard RAM writes
  // ================================================================================================
  logic             vv;
  logic [P-1:0]     h, dlt, hd_wdata;
  vnu_array #(.P(P), .W_A(W_A), .W_M(W_M), .IDX_W(IDX_W), .AUPD(AUPD)) u_vnu (
    .clk, .rst_n,
    .load_i (vnu_load), .f1_i (res_f1), .f2_i (res_f2), .idx_i (res_idx), .sgn_i (res_sgn),
    .valid_i (vnu_valid), .q_i (q_rdata), .rpos_i (rpos),
    .valid_o (vv), .rnew_o (rnew), .app_o (app_o), .h_o (h), .dlt_o (dlt));

  if (D > 1) begin : g_wrot
    // natural-order storage: word lane j = lane (j - k) mod P, k = wsh (dec_ctrl), rotator sh = (P - k) mod P
    logic [P*(W_A+1)-1:0] wd_in, wd_out;
    logic [PW-1:0]        wsh_inv;
    logic                 unused_wv;
    assign wsh_inv = PW'(0) - wsh;
    for (genvar i = 0; i < P; i++) begin : g_pk
      assign wd_in[i*(W_A+1) +: W_A+1] = {h[i], app_o[i*W_A +: W_A]};
      assign app_wdata[i*W_A +: W_A]   = wd_out[i*(W_A+1) +: W_A];
      assign hd_wdata[i]               = wd_out[i*(W_A+1) + W_A];
    end
    cyc_shift #(.N(P), .W(W_A + 1), .SRC2(1'b0), .PIPE(0)) u_wsh (
      .clk, .rst_n,
      .valid_i (vv), .d_i (wd_in), .d2_i ('0), .sel2_i (1'b0), .sh_i (wsh_inv),
      .valid_o (unused_wv), .q_o (wd_out));
  end else begin : g_nowrot
    // relative storage: the written word keeps the lane order of the writing layer
    assign app_wdata = app_o;
    assign hd_wdata  = h;
    logic unused_wsh;
    assign unused_wsh = ^wsh;
  end

  ram_sdp #(.W(P), .DEPTH(2 * NB * D), .RD_LAT(1)) u_hd (
    .clk, .rst_n,
    .we_i (hd_we), .waddr_i (hd_waddr), .wdata_i (hd_wdata),
    .re_i (hd_re_i), .raddr_i (hd_raddr_i), .rdata_o (hd_rdata_o));

  // ================================================================================================
  // early termination unit
  // ================================================================================================
  logic                  synd_zero, etb_ok, ns_valid;
  logic [HCHG_W-1:0]     hchg;
  logic [NUNSAT_W-1:0]   nunsat;
  et_unit #(.Z(Z), .MB(MB), .P(P), .OTH(OTH), .ET_LAT(ET_LAT), .NUNSAT_W(NUNSAT_W), .HCHG_W(HCHG_W)) u_et (
    .clk, .rst_n,
    .cw_clr_i (et_cw_clr), .mode_i (et_mode),
    .w_valid_i (et_w_valid), .w_layer_i (et_layer), .w_set_i (et_set), .w_first_i (et_first),
    .h_i (h), .ha_i (h ^ dlt), .noth_i (et_noth), .ol_i (et_ol), .osh_i (et_osh),
    .iter_end_i (et_iter_end), .w_it_i (et_w_it),
    .par_valid_i (res_valid), .par_bad_i (par_any), .par_first_i (et_par_first), .unit_it_i (et_unit_it),
    .dec_valid_o (et_dec), .stop_o (et_stop), .synd_zero_o (synd_zero), .etb_ok_o (etb_ok),
    .hchg_o (hchg), .nunsat_valid_o (ns_valid), .nunsat_o (nunsat));

  // ================================================================================================
  // result record (control of this level)
  // ================================================================================================
  logic                dok_q, pend_q, done_q;
  logic [HCHG_W-1:0]   dhchg_q;
  logic [ITER_W-1:0]   s_iters_q;
  logic                s_ok_q, s_half_q;
  logic [HCHG_W-1:0]   s_hchg_q;
  // candidate of every decision (datapath registers, enable = the decision)
  always_ff @(posedge clk)
    if (et_dec) begin
      dok_q   <= (et_mode == ldpc_pkg::ET_NONE) ? synd_zero : et_stop;
      dhchg_q <= hchg;
    end
  // staged at dec_ctrl's cw_done (final decision + 1), completed by the nunsat of that decision
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      pend_q <= 1'b0;
      done_q <= 1'b0;
    end else begin
      done_q <= pend_q && ns_valid;
      if (c_done)                  pend_q <= 1'b1;
      else if (pend_q && ns_valid) pend_q <= 1'b0;
    end
  always_ff @(posedge clk) begin
    if (c_done) begin
      s_iters_q <= c_iters;
      s_ok_q    <= dok_q;
      s_hchg_q  <= dhchg_q;
      s_half_q  <= c_half;
    end
    if (pend_q && ns_valid) begin
      st_iters_o  <= s_iters_q;
      st_ok_o     <= s_ok_q;
      st_hchg_o   <= s_hchg_q;
      st_half_o   <= s_half_q;
      st_nunsat_o <= nunsat;
    end
  end
  assign cw_done_o = done_q;
  assign busy_o    = c_busy || pend_q || done_q;

  // outputs of the sub-modules not used at this level (equal to control signals above by construction)
  logic unused;
  assign unused = ^{sh_v, dv, res_par, etb_ok, c_start, vv};

endmodule
