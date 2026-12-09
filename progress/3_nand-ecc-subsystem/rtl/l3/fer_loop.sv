// fer_loop: PL Monte Carlo FER loop (L3, no AXI yet), docs/spec/fer_arch.md; scope.md 5.1.
//
// Frames f = 0 .. nfr-1 of a run: message of (cfg_seed_i, stream cfg_f0_i + f) (model/tools/fer.c frame, golden
// g_frame) -> IP3 encoder -> IP5 channel emulator -> IP2 LLR table (format 2) -> IP1 decoder -> information bits
// compared with a regenerated reference message -> counters equal to fer.c's (fer_arch.md 3).
//
// Structure (this module is instances, wiring and the loop control only):
//   dp_gen (data)   message beats -> ldpc_enc_core; generator state after the message -> state FIFO
//   sync_fifo       state FIFO (W 128, SFD entries) -> chan_emu_core state channel
//   ldpc_enc_core   codeword beats -> chan_emu_core
//   chan_emu_core   grid region beats (llr_gen format 2) -> llr_gen
//   llr_gen         fmt 2, table lut_i -> llr_load -> ldpc_dec_core (LLR halves, credit)
//   ldpc_dec_core   run_i = busy; iter_max / et_mode from the cfg ports
//   out_pack        out_en = stat_en = out_info = 1: per frame KB information beats + 1 status beat; commands
//                   accepted at once (cmd_ready_i = 1), wr_done_i from fer_cmp
//   dp_gen (ref)    the same messages again -> fer_cmp
//   fer_cmp         compare, frame result fr_*, counters, hit (max_fe)
// Loop control of this level:
//   start (start_i while idle, cycle v): both dp_gen start (seed, f0, nfr, zero), fer_cmp clr (nfr, max_fe),
//   out_pack start, counters of this level cleared; busy_o from v + 1.
//   data dp_gen stop_i = stop_q || hit (stop_q: a stop_i pulse during the run).
//   nem_q: frames sent to IP5 (data dp_gen state handshakes); ncp_q: frame results (fer_cmp fr_valid_o).
//   end (cycle e): busy, data dp_gen fin_o, ncp_q = nem_q, no frame result in this cycle -> busy_o 0 and done_o 1
//   from e + 1; the reference dp_gen is aborted at e (it may have started frames beyond the last one).
//   cyc_o = busy cycles of the run (v + 1 .. e), cnt_range_o = llr_load range events (LUT entries out of range).
// Configuration ports are static while busy_o (simulation FL_CFG); tw_* only while idle (dropped while busy,
// simulation FL_TWBUSY); start_i while busy is ignored (FL_START).
// Reset: control registers here (busy, stop, counters). Everything else in the sub-modules.
module fer_loop
  import ldpc_code_pkg::*;
#(
  parameter  int G       = 10,                  // chan_emu lanes: 1, 2, 5, 10
  parameter  int DW      = 16,                  // sm_seed digit width
  parameter  int SFD     = 4,                   // state FIFO entries (>= 2)
  parameter  int ENC_OFD = 2,
  parameter  int CE_OFD  = 16,
  parameter  int P       = ldpc_code_pkg::Z,    // decoder lanes
  parameter  int SH_PIPE = ldpc_pkg::SH_PIPE,
  parameter  int QD      = ldpc_pkg::QD,
  parameter  int ET_LAT  = ldpc_pkg::ET_LAT,
  localparam int W_CH    = ldpc_pkg::W_CH,
  localparam int NEW     = $clog2(K + 1)
) (
  input  logic               clk,
  input  logic               rst_n,
  // run configuration (sampled at start / static while busy)
  input  logic [63:0]        cfg_seed_i,
  input  logic [63:0]        cfg_f0_i,
  input  logic [31:0]        cfg_nfr_i,
  input  logic [31:0]        cfg_max_fe_i,     // 0: no limit
  input  logic               cfg_zero_i,
  input  logic [5:0]         cfg_iter_max_i,
  input  logic [1:0]         cfg_et_i,
  input  logic [5:0]         cfg_npt_i,
  input  logic [1:0]         cfg_ob_i,
  input  logic [23:0]        cfg_sof_i,
  input  logic [64*W_CH-1:0] lut_i,            // LLR of grid region q (full[q])
  // channel table write (idle only)
  input  logic               tw_en_i,
  input  logic [2:0]         tw_s_i,
  input  logic [5:0]         tw_j_i,
  input  logic [31:0]        tw_d_i,
  // control and status
  input  logic               start_i,
  input  logic               stop_i,
  output logic               busy_o,
  output logic               done_o,
  // counters (fer_arch.md 3)
  output logic [31:0]        cnt_frames_o,
  output logic [31:0]        cnt_fe_o,
  output logic [31:0]        cnt_fe_info_o,
  output logic [31:0]        cnt_undet_o,
  output logic [31:0]        cnt_ok_o,
  output logic [47:0]        cnt_be_o,
  output logic [39:0]        cnt_iters_o,
  output logic [5:0]         cnt_itmax_ok_o,
  output logic [31:0]        cnt_range_o,
  output logic [47:0]        cyc_o,
  // frame results
  output logic               fr_valid_o,
  output logic [31:0]        fr_idx_o,
  output logic [NEW-1:0]     fr_nei_o,
  output logic               fr_ok_o,
  output logic [5:0]         fr_iters_o,
  output logic [10:0]        fr_nunsat_o,
  output logic               fr_fe_o,
  output logic               fr_cnt_o
);
  localparam int D   = (P > 0 && Z % P == 0) ? Z / P : 1;
  localparam int HAW = $clog2(2 * NB * D);
  localparam int CW  = (NB > 1) ? $clog2(NB) : 1;
  localparam int LPB = (Z % 16 == 0) ? 16 : 8;

  if (SFD < 2) $error("fer_loop: SFD=%0d must be >= 2", SFD);
  if (K % 64 != 0) $error("fer_loop: K=%0d must be a multiple of 64", K);

  // ================================================================================================
  // loop control
  // ================================================================================================
  logic        busy_q, done_q, stop_q, start, fin_end, hit, dg_fin, s_hs, fr_v;
  logic [31:0] nem_q, ncp_q, nrg_q;
  logic [47:0] cyc_q;
  logic        range_ev;
  assign start   = start_i && !busy_q;
  assign fin_end = busy_q && dg_fin && (ncp_q == nem_q) && !fr_v;

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      busy_q <= 1'b0;
      done_q <= 1'b0;
      stop_q <= 1'b0;
      nem_q  <= '0;
      ncp_q  <= '0;
      nrg_q  <= '0;
      cyc_q  <= '0;
    end else begin
      done_q <= fin_end;
      if (start) begin
        busy_q <= 1'b1;
        stop_q <= 1'b0;
        nem_q  <= '0;
        ncp_q  <= '0;
        nrg_q  <= '0;
        cyc_q  <= '0;
      end else begin
        if (fin_end) busy_q <= 1'b0;
        if (busy_q && stop_i) stop_q <= 1'b1;
        if (s_hs) nem_q <= nem_q + 32'd1;
        if (fr_v) ncp_q <= ncp_q + 32'd1;
        if (range_ev) nrg_q <= nrg_q + 32'd1;
        if (busy_q) cyc_q <= cyc_q + 48'd1;
      end
    end

  assign busy_o      = busy_q;
  assign done_o      = done_q;
  assign cnt_range_o = nrg_q;
  assign cyc_o       = cyc_q;

  // ================================================================================================
  // message and state source
  // ================================================================================================
  logic         m_valid, m_ready, s_valid, s_ready, sf_valid, sf_ready;
  logic [63:0]  m_data;
  logic [127:0] s_data, sf_data;
  dp_gen #(.K(K), .DW(DW)) u_dg (
    .clk, .rst_n, .start_i (start), .seed_i (cfg_seed_i), .f0_i (cfg_f0_i), .nfr_i (cfg_nfr_i), .zero_i (cfg_zero_i),
    .stop_i (stop_q || hit), .abort_i (1'b0),
    .m_valid_o (m_valid), .m_ready_i (m_ready), .m_data_o (m_data),
    .s_valid_o (s_valid), .s_ready_i (s_ready), .s_data_o (s_data), .fin_o (dg_fin), .busy_o ());
  assign s_hs = s_valid && s_ready;

  sync_fifo #(.W(128), .DEPTH(SFD)) u_sf (
    .clk, .rst_n, .in_valid_i (s_valid), .in_ready_o (s_ready), .in_data_i (s_data),
    .out_valid_o (sf_valid), .out_ready_i (sf_ready), .out_data_o (sf_data), .level_o ());

  // ================================================================================================
  // encoder -> channel emulator -> LLR table -> decoder
  // ================================================================================================
  logic        e_valid, e_ready, c_valid, c_ready, ce_idle;
  logic [63:0] e_data, c_data;
  ldpc_enc_core #(.OFD(ENC_OFD)) u_enc (
    .clk, .rst_n, .in_valid_i (m_valid), .in_ready_o (m_ready), .in_data_i (m_data),
    .out_valid_o (e_valid), .out_ready_i (e_ready), .out_data_o (e_data), .out_last_o ());

  chan_emu_core #(.G(G), .OFD(CE_OFD)) u_ce (
    .clk, .rst_n, .cfg_npt_i, .cfg_ob_i, .cfg_sof_i,
    .tw_en_i (tw_en_i && !busy_q), .tw_s_i, .tw_j_i, .tw_d_i,
    .st_valid_i (sf_valid), .st_ready_o (sf_ready), .st_i (sf_data),
    .in_valid_i (e_valid), .in_ready_o (e_ready), .in_data_i (e_data),
    .out_valid_o (c_valid), .out_ready_i (c_ready), .out_data_o (c_data), .out_last_o (), .idle_o (ce_idle));

  logic             lg_valid, lg_ready;
  logic [LPB*8-1:0] lg_data;
  llr_gen #(.Z(Z), .NB(NB), .W_CH(W_CH), .LPB(LPB)) u_lg (
    .clk, .rst_n, .fmt_i (2'd2), .lut_i,
    .in_valid_i (c_valid), .in_ready_o (c_ready), .in_data_i (c_data),
    .out_valid_o (lg_valid), .out_ready_i (lg_ready), .out_data_o (lg_data));

  logic              llr_we, llr_rel, ll_rdy;
  logic [HAW-1:0]    llr_waddr;
  logic [P*W_CH-1:0] llr_wdata;
  llr_load #(.P(P), .Z(Z), .NB(NB), .W_CH(W_CH), .LPB(LPB)) u_ld (
    .clk, .rst_n,
    .in_valid_i (lg_valid), .in_ready_o (lg_ready), .in_data_i (lg_data),
    .rel_i (llr_rel), .llr_we_o (llr_we), .llr_waddr_o (llr_waddr), .llr_wdata_o (llr_wdata),
    .rdy_o (ll_rdy), .sat_cw_o (), .range_ev_o (range_ev));

  logic                         hd_re, hd_free, cw_done, st_ok, st_half;
  logic [HAW-1:0]               hd_raddr;
  logic [P-1:0]                 hd_rdata;
  logic [CW-1:0]                un_a;
  logic [LZ-1:0]                un_sh;
  logic [ldpc_pkg::ITER_W-1:0]  st_iters;
  logic [ldpc_pkg::NUNSAT_W-1:0] st_nunsat;
  logic [ldpc_pkg::HCHG_W-1:0]  st_hchg;
  ldpc_dec_core #(.P(P), .QD(QD), .SH_PIPE(SH_PIPE), .ET_LAT(ET_LAT)) u_dec (
    .clk, .rst_n,
    .run_i (busy_q), .iter_max_i (cfg_iter_max_i), .et_mode_i (cfg_et_i),
    .llr_we_i (llr_we), .llr_waddr_i (llr_waddr), .llr_wdata_i (llr_wdata), .llr_rdy_i (ll_rdy),
    .llr_rel_o (llr_rel),
    .hd_re_i (hd_re), .hd_raddr_i (hd_raddr), .hd_rdata_o (hd_rdata), .hd_free_i (hd_free),
    .un_a_i (un_a), .un_sh_o (un_sh),
    .cw_done_o (cw_done), .st_iters_o (st_iters), .st_ok_o (st_ok), .st_nunsat_o (st_nunsat),
    .st_hchg_o (st_hchg), .st_half_o (st_half),
    .busy_o (), .in_wait_o (), .hd_wait_o ());

  // ================================================================================================
  // decoder output -> compare
  // ================================================================================================
  logic        wd_valid, wd_ready, wr_done, r_valid, r_ready;
  logic [63:0] wd_data, r_data;
  out_pack #(.P(P), .Z(Z), .NB(NB), .MB(MB), .AW(32), .LEN_W(32)) u_op (
    .clk, .rst_n,
    .start_i (start), .out_addr_i ('0), .stat_addr_i ('0), .out_en_i (1'b1), .stat_en_i (1'b1), .out_info_i (1'b1),
    .cw_done_i (cw_done), .st_half_i (st_half), .st_iters_i (st_iters), .st_ok_i (st_ok),
    .st_nunsat_i (st_nunsat), .st_hchg_i (st_hchg), .st_sat_i (1'b0),
    .hd_re_o (hd_re), .hd_raddr_o (hd_raddr), .hd_rdata_i (hd_rdata), .un_a_o (un_a), .un_sh_i (un_sh),
    .hd_free_o (hd_free),
    .cmd_valid_o (), .cmd_ready_i (1'b1), .cmd_addr_o (), .cmd_bytes_o (),
    .wd_valid_o (wd_valid), .wd_ready_i (wd_ready), .wd_data_o (wd_data), .wr_done_i (wr_done), .done_o ());

  dp_gen #(.K(K), .DW(DW)) u_rg (
    .clk, .rst_n, .start_i (start), .seed_i (cfg_seed_i), .f0_i (cfg_f0_i), .nfr_i (cfg_nfr_i), .zero_i (cfg_zero_i),
    .stop_i (1'b0), .abort_i (fin_end),
    .m_valid_o (r_valid), .m_ready_i (r_ready), .m_data_o (r_data),
    .s_valid_o (), .s_ready_i (1'b1), .s_data_o (), .fin_o (), .busy_o ());

  fer_cmp #(.K(K)) u_cmp (
    .clk, .rst_n, .clr_i (start), .nfr_i (cfg_nfr_i), .max_fe_i (cfg_max_fe_i),
    .h_valid_i (wd_valid), .h_ready_o (wd_ready), .h_data_i (wd_data),
    .r_valid_i (r_valid), .r_ready_o (r_ready), .r_data_i (r_data),
    .wr_done_o (wr_done),
    .fr_valid_o (fr_v), .fr_idx_o, .fr_nei_o, .fr_ok_o, .fr_iters_o, .fr_nunsat_o, .fr_fe_o, .fr_cnt_o,
    .cnt_frames_o, .cnt_fe_o, .cnt_fe_info_o, .cnt_undet_o, .cnt_ok_o, .cnt_be_o, .cnt_iters_o, .cnt_itmax_ok_o,
    .hit_o (hit), .frz_o ());
  assign fr_valid_o = fr_v;

`ifndef SYNTHESIS
  logic [64*W_CH+41-1:0] cfg_prev;
  always @(posedge clk)
    if (rst_n === 1'b1) begin
      if (start_i === 1'b1 && busy_q === 1'b1) $error("FL_START fer_loop %m: start_i while busy (ignored)");
      if (tw_en_i === 1'b1 && busy_q === 1'b1) $error("FL_TWBUSY fer_loop %m: table write while busy (dropped)");
      if (busy_q === 1'b1 && cfg_prev !== {cfg_iter_max_i, cfg_et_i, cfg_npt_i, cfg_ob_i, cfg_sof_i, cfg_zero_i, lut_i})
        $error("FL_CFG fer_loop %m: configuration changed while busy");
      cfg_prev <= {cfg_iter_max_i, cfg_et_i, cfg_npt_i, cfg_ob_i, cfg_sof_i, cfg_zero_i, lut_i};
      if (fin_end === 1'b1 && ce_idle !== 1'b1) $error("FL_END fer_loop %m: run ended with the channel emulator busy");
    end
`endif
endmodule
