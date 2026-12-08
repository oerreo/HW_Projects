// tb_ldpc_dec_core: ldpc_dec_core (rtl/l2/ldpc_dec_core.sv), N4-6. Codeword-level self-checking TB with the golden
// decoder (tb/dpi, gd_decode_trace with the layer edge order = RTL ROM read order, tb_frame_pkg fr_open), plus
// internal monitors at every kernel boundary. The TB is the core's environment: LLR loader (two halves, llr_rdy /
// llr_rel), output (reads the hard half after cw_done_o, un_a/un_sh, then hd_free), per-codeword configuration
// (iter_max, et_mode before each codeword's first read) and run_i.
//
// Golden: per codeword k (context k mod 2, so that the tail of codeword k and the reads of k+1 can overlap), config
// (W_CH, W_M, W_A, NMS, cap = itmax, et = mode, AUPD). Trace iteration index = it - 1.
// Checks (negedge; inputs driven at posedge with non-blocking assignments):
//   reads     program order (codeword, iteration, layer, check set g, read slot j) kept by the TB; source (LLR
//             buffer only for iteration 1 and FIRST_L[col] = layer) and addresses (LLR half k mod 2, word c*D +
//             (g + S) mod D, R (LAYER_BASE + j)*D + g) recomputed from SHIFT. After the golden's last iteration
//             below the cap, the reads of the next iteration are speculative (not compared); the first LLR read
//             after that starts the next codeword (the core decided 'stop'). A completed speculative iteration
//             or an unexpected LLR read is an error.
//   lanes     cnu_array input at t+A-1: a (shifter output) = LI, R_old = ROLD (iteration > 1; mask = 1 in iteration
//             1), first/last/slot; Q ring write at t+A: d = LI - ROLD, ha = LI < 0, sat(d) = Q; CNU result at
//             t_last+A+1: f1, f2, idx (RTL ROM order golden: bit-exact, hierarchy.md 4), sgn, par of every check
//             of the unit (lane u = check g + D*u)
//   writes    program order of the iterations kept (write ROM order WR_COL / WR_RPOS); APP / R / hard addresses
//             recomputed from SHIFT; vnu_array outputs app = LO, rnew = RNEW, h = LO < 0, dlt = h ^ (LI < 0) of the
//             read slot rpos; RAM write data (P < Z: word lane (u + k) mod P = lane u, k = ((g + S) div D) mod P)
//   iteration the cycle after the last write of every iteration: the whole APP RAM and the codeword's hard RAM half
//             against gd_tr_iter (column c undone by the rotation of its last layer for P = Z, strided for P < Z)
//   decision  et_unit decision exactly ET_LAT after the iteration's last write: synd_zero (gd_syndrome_vec of the
//             iteration hard), etb_ok (gd_tr_etb), hchg (cumulative), stop by the codeword's mode, et_mode_o; the
//             final decision must be at the golden's iteration count; nunsat exactly MB + 4 after the last write
//   result    cw_done_o exactly MB + 5 - ET_LAT after the final decision, in order: st_iters, st_ok, st_nunsat,
//             st_hchg (gd_decode, gd_hchg), st_half
//   output    hard half read through hd_re (RD_LAT 1) and un_sh (UNL_SH recomputed): final hard = golden hard
//   credits   llr_rel the cycle after the last iteration-1 read; LLR half and hard half reuse by the TB protocol
//   cycles    per codeword: start (first read), final decision, cw_done; +CLOSED=1 checks ip1_arch.md 6.5:
//             latency start..decision 276 N + 40, period 276 N + 40 (ET stop) / 276 N (cap); iteration start spacing
//             (iterations >= 2) 276 (P = Z), 549 (P = Z/2), 1,095 (P = Z/4) with ET on
// Frames (+KIND bits): 1 FK_SAT (7, ET none 8), 2 FK_DEG2 (16, ET-A 20, codes with MB >= 8), 4 +NCH channel frames,
// 8 +NRF random frames, 16 all single errors (hard +-A on a random codeword, n frames), 32 all double errors
// (n(n-1)/2), 64 extra directional (erasure, all +-1, all +-CHMAX in each mode), 128 +NFILT random frames whose
// golden iteration count (ET-A, cap 20) is +FILTN, 256 +NNOE error-free frames (hard +-CHMAX), 512 +NNOISE frames
// with 20 % wrong signs. Configuration of the random kinds: +ETM (-1 random: ET-A 50 %, ET-B 25 %, none 25 %),
// +ITMAX (0 random: 1..4 50 %, 5..10 35 %, 11..ITHI 15 %), +ITHI (default 20). +SHUF=1 shuffles the frame order.
// Stall profile +PROF: 0 none, 1 moderate, 2 heavy (LLR load delay and gaps, output delay, read gaps and release
// delay, run_i drops). +MAXF limits the number of frames.
`timescale 1ns / 1ps
module tb_ldpc_dec_core #(
  parameter int P       = ldpc_code_pkg::Z,
  parameter int QD      = ldpc_pkg::QD,
  parameter int SH_PIPE = ldpc_pkg::SH_PIPE,
  parameter int ET_LAT  = ldpc_pkg::ET_LAT,
  parameter int W_CH    = 6,
  parameter int W_M     = 7,
  parameter int W_A     = 8,
  parameter int NMS_NUM = 12,
  parameter bit AUPD    = 1'b1
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;
  import tb_frame_pkg::*;
  import ldpc_code_pkg::CODE_NAME, ldpc_code_pkg::MB, ldpc_code_pkg::NB, ldpc_code_pkg::Z, ldpc_code_pkg::E,
         ldpc_code_pkg::LZ, ldpc_code_pkg::LAYER_DC, ldpc_code_pkg::LAYER_BASE, ldpc_code_pkg::FIRST_L,
         ldpc_code_pkg::RD_COL, ldpc_code_pkg::WR_COL, ldpc_code_pkg::WR_RPOS, ldpc_code_pkg::SHIFT;

  localparam int D       = Z / P;
  localparam int A       = SH_PIPE + 2;
  localparam int ITER_W  = ldpc_pkg::ITER_W;
  localparam int IDX_W   = ldpc_pkg::IDX_W;
  localparam int NUNSAT_W = ldpc_pkg::NUNSAT_W;
  localparam int HCHG_W  = ldpc_pkg::HCHG_W;
  localparam int HAW     = $clog2(2 * NB * D);
  localparam int APP_AW  = (NB * D > 1) ? $clog2(NB * D) : 1;
  localparam int R_AW    = (E * D > 1) ? $clog2(E * D) : 1;
  localparam int CW      = (NB > 1) ? $clog2(NB) : 1;
  localparam int PW      = (P > 1) ? $clog2(P) : 1;
  localparam int CHMAX   = 2 ** (W_CH - 1) - 1;
  localparam int MMAX    = 2 ** (W_M - 1) - 1;
  localparam int W_F     = W_M - 1;
  localparam int W_QE    = W_A + 2;
  localparam int NV      = NB * Z;
  localparam int HM      = 64;
  localparam int NS_LAT  = MB + 4 - ET_LAT;      // decision -> nunsat_valid (et_unit NUNSAT_LAT - LATENCY)
  localparam int RES_LAT = MB + 5 - ET_LAT;      // final decision -> cw_done_o (ldpc_dec_core header)

  tb_checker c_rd = new("reads"), c_li = new("lane_in"), c_q = new("q_entry"), c_cn = new("cnu_result"),
             c_wr = new("writes"), c_lo = new("lane_out"), c_mem = new("iter_mem"), c_dec = new("decision"),
             c_ns = new("nunsat"), c_res = new("result"), c_out = new("output"), c_cred = new("credits"),
             c_prog = new("progress"), c_cyc = new("closed_form"), c_ev = new("ev_model");

  // ---------------------------------------------------------------------------------------------
  // DUT
  // ---------------------------------------------------------------------------------------------
  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic                 run = 1'b0, llr_we = 1'b0, llr_rdy = 1'b0, hd_re = 1'b0, hd_free = 1'b0;
  logic [ITER_W-1:0]    iter_max = '0;
  logic [1:0]           et_mode = '0;
  logic [HAW-1:0]       llr_waddr = '0, hd_raddr = '0;
  logic [P*W_CH-1:0]    llr_wdata = '0;
  logic [CW-1:0]        un_a = '0;
  logic                 llr_rel, cw_done, st_ok, st_half, busy, in_wait, hd_wait;
  logic [P-1:0]         hd_rdata;
  logic [LZ-1:0]        un_sh;
  logic [ITER_W-1:0]    st_iters;
  logic [NUNSAT_W-1:0]  st_nunsat;
  logic [HCHG_W-1:0]    st_hchg;

  ldpc_dec_core #(.P(P), .QD(QD), .SH_PIPE(SH_PIPE), .ET_LAT(ET_LAT), .W_CH(W_CH), .W_M(W_M), .W_A(W_A),
                  .NMS_NUM(NMS_NUM), .AUPD(AUPD)) dut (
    .clk, .rst_n,
    .run_i (run), .iter_max_i (iter_max), .et_mode_i (et_mode),
    .llr_we_i (llr_we), .llr_waddr_i (llr_waddr), .llr_wdata_i (llr_wdata), .llr_rdy_i (llr_rdy),
    .llr_rel_o (llr_rel),
    .hd_re_i (hd_re), .hd_raddr_i (hd_raddr), .hd_rdata_o (hd_rdata), .hd_free_i (hd_free),
    .un_a_i (un_a), .un_sh_o (un_sh),
    .cw_done_o (cw_done), .st_iters_o (st_iters), .st_ok_o (st_ok), .st_nunsat_o (st_nunsat),
    .st_hchg_o (st_hchg), .st_half_o (st_half),
    .busy_o (busy), .in_wait_o (in_wait), .hd_wait_o (hd_wait)
  );

  // ---------------------------------------------------------------------------------------------
  // code helpers (from SHIFT)
  // ---------------------------------------------------------------------------------------------
  function automatic int last_l(int c);
    for (int r = MB - 1; r >= 0; r--) if (SHIFT[r][c] >= 0) return r;
    return -1;
  endfunction
  function automatic int word_of(int r, int c, int g); return (D > 1) ? (g + SHIFT[r][c]) % D : 0; endfunction
  function automatic int krot_of(int r, int c, int g); return (D > 1) ? ((g + SHIFT[r][c]) / D) % P : 0; endfunction
  function automatic int sat(int x, int m); return (x > m) ? m : (x < -m) ? -m : x; endfunction
  // variable of lane u of memory word wi (column c = wi / D, b = wi mod D), storage of the APP / hard RAM
  function automatic int var_of(int wi, int u);
    int c = wi / D, b = wi % D;
    if (D > 1) return c * Z + b + D * u;
    return c * Z + (u + SHIFT[last_l(c)][c]) % Z;
  endfunction

  // ---------------------------------------------------------------------------------------------
  // frames and golden
  // ---------------------------------------------------------------------------------------------
  class frame_c;
    byte   l[];
    int    itmax, mode;
    string tag;
  endclass
  class gcw_c;
    int    iters, ok, synd, hchg, itmax, mode, start_t = -1, dec_t = -1, done_t = -1;
    byte   hard[];
    string tag;
  endclass
  frame_c frames[$];
  gcw_c   gc[$];
  chandle gx[2];
  int     gx_own[2] = '{-1, -1};
  int     etm = -1, itmax_f = 0, ithi = 20;

  function automatic void rand_cfg(frame_c f);
    int u = $urandom_range(99);
    if (etm >= 0) f.mode = etm;
    else f.mode = (u < 50) ? 1 : (u < 75) ? 2 : 0;
    if (itmax_f > 0) f.itmax = itmax_f;
    else begin
      u = $urandom_range(99);
      f.itmax = (u < 50) ? $urandom_range(1, 4) : (u < 85) ? $urandom_range(5, 10) : $urandom_range(11, ithi);
    end
  endfunction
  function automatic void add_frame(byte l[], int itmax, int mode, string tag);
    frame_c f = new;
    f.l = l; f.itmax = itmax; f.mode = mode; f.tag = tag;
    frames.push_back(f);
  endfunction

  function automatic void golden_start(int k, int c);
    frame_c f = frames[k];
    gcw_c   x = new;
    int     ctx = k % 2, it, sy;
    fr_cfg(gx[ctx], W_CH, W_M, W_A, NMS_NUM, f.itmax, f.mode, AUPD);
    x.hard = new[NV];
    x.ok = gd_decode_trace(gx[ctx], f.l, x.hard, it, sy);
    if (x.ok < 0) $fatal(1, "TB_GOLDEN gd_decode_trace failed (cw %0d %s)", k, f.tag);
    x.iters = it; x.synd = sy; x.hchg = gd_hchg(gx[ctx]); x.itmax = f.itmax; x.mode = f.mode; x.tag = f.tag;
    x.start_t = c;
    gx_own[ctx] = k;
    if (gc.size() != k) $fatal(1, "TB_GOLDEN codeword %0d started out of order (%0d known)", k, gc.size());
    gc.push_back(x);
  endfunction

  function automatic void tl(int k, int it, int L, int kind, int j, ref shortint v[]);
    if (gx_own[k % 2] != k) $fatal(1, "TB_GOLDEN context of cw %0d reused by cw %0d", k, gx_own[k % 2]);
    if (gd_tr_lane(gx[k % 2], it - 1, L, kind, j, v) <= 0)
      $fatal(1, "TB_GOLDEN gd_tr_lane cw %0d it %0d layer %0d kind %0d slot %0d", k, it, L, kind, j);
  endfunction

  // ---------------------------------------------------------------------------------------------
  // environment state
  // ---------------------------------------------------------------------------------------------
  int  prof = 0, cyc = 0, seed, nfr = 0, closed = 0;
  int  n_started = 0, n_done = 0, n_out = 0, last_progress = 0;
  // read program-order pointer
  int  rp_k = 0, rp_it = 1, rp_L = 0, rp_g = 0, rp_j = 0, rd_last_it1_t = -1, rel_cnt = 0;
  bit  rp_new = 1, rp_spec = 0;
  typedef struct { bit v, spec, last; int k, it, L, g, j; } rh_t;
  rh_t rh[HM];
  // write program-order pointer
  int  wp_k = 0, wp_it = 1, wp_L = 0, wp_g = 0, wp_i = 0;
  // per-iteration expectations (from the iteration's last write)
  class itx_c;
    int      k, it, w_t, nun, hc;
    bit      sz, etb;
    shortint app[];
    byte     hard[];
  endclass
  itx_c mem_q[$], dec_q[$], ns_q[$];
  int   res_q[$], res_t[$];
  // output jobs
  int   outq[$];
  typedef struct { int t, k, wi; } ord_t;
  ord_t orq[$];
  // LLR loader
  bit   lh_free[2] = '{1, 1};
  // statistics
  longint n_lane_vals = 0;
  int   n_reads = 0, n_spec = 0, n_writes = 0, n_iters = 0, n_inwait = 0, n_hdwait = 0, n_stop = 0, n_cap = 0;
  int   it_start[longint];
  // viewer trace (+VTRACE, end of this file)
  localparam int NSMP = (P >= 8) ? 8 : P;
  int    vt_fd = 0;
  bit    vt_hdr = 0;
  string vt_path = "";

  function automatic int hm(int c); return ((c % HM) + HM) % HM; endfunction

  // ---------------------------------------------------------------------------------------------
  // stall delays
  // ---------------------------------------------------------------------------------------------
  function automatic int d_llr();
    int u = $urandom_range(99);
    if (prof == 0) return 0;
    if (prof == 1) return (u < 60) ? 0 : (u < 90) ? $urandom_range(1, 60) : $urandom_range(61, 600);
    return (u < 30) ? 0 : (u < 70) ? $urandom_range(1, 300) : $urandom_range(301, 3000);
  endfunction
  function automatic int d_out();
    int u = $urandom_range(99);
    if (prof == 0) return 0;
    if (prof == 1) return (u < 50) ? 0 : (u < 90) ? $urandom_range(1, 100) : $urandom_range(101, 800);
    return (u < 20) ? 0 : (u < 60) ? $urandom_range(1, 300) : $urandom_range(301, 4000);
  endfunction
  function automatic bit gap();
    if (prof == 0) return 0;
    return $urandom_range(99) < ((prof == 1) ? 10 : 40);
  endfunction

  // ---------------------------------------------------------------------------------------------
  // drivers (posedge, non-blocking)
  // ---------------------------------------------------------------------------------------------
  int ld_k = 0, ld_st = 0, ld_t = 0, ld_i = 0, run_off_until = 0;
  int o_st = 0, o_t = 0, o_i = 0, o_k = 0;
  bit rdy_pend = 0;
  task automatic drive();
    // configuration of the next codeword to start
    if (n_started < nfr) begin
      iter_max <= ITER_W'(frames[n_started].itmax);
      et_mode  <= 2'(frames[n_started].mode);
    end
    if (prof == 2 && cyc >= run_off_until && $urandom_range(999) == 0) run_off_until = cyc + $urandom_range(1, 400);
    run <= (cyc >= run_off_until);
    // LLR loader: codeword ld_k into half ld_k mod 2
    llr_we  <= 1'b0;
    llr_rdy <= 1'b0;
    if (rdy_pend) begin llr_rdy <= 1'b1; rdy_pend = 0; end
    case (ld_st)
      0: if (ld_k < nfr && lh_free[ld_k % 2]) begin
           lh_free[ld_k % 2] = 0;
           ld_t = cyc + d_llr();
           ld_i = 0;
           ld_st = 1;
         end
      1: if (cyc >= ld_t && !gap()) begin
           logic [P*W_CH-1:0] wd;
           int c = ld_i / D, b = ld_i % D;
           for (int u = 0; u < P; u++) wd[u*W_CH +: W_CH] = W_CH'(frames[ld_k].l[c * Z + b + D * u]);
           llr_we    <= 1'b1;
           llr_waddr <= HAW'((ld_k % 2) * NB * D + ld_i);
           llr_wdata <= wd;
           ld_i++;
           if (ld_i == NB * D) begin
             if ($urandom_range(1)) llr_rdy <= 1'b1; else rdy_pend = 1;
             ld_k++;
             ld_st = 0;
           end
         end
      default: ;
    endcase
    // output: read the hard half of a finished codeword, then release it
    hd_re   <= 1'b0;
    hd_free <= 1'b0;
    case (o_st)
      0: if (outq.size() > 0) begin
           o_k = outq.pop_front();
           o_t = cyc + d_out();
           o_i = 0;
           o_st = 1;
         end
      1: if (cyc >= o_t && !gap()) begin
           hd_re    <= 1'b1;
           hd_raddr <= HAW'((o_k % 2) * NB * D + o_i);
           un_a     <= CW'(o_i / D);
           orq.push_back('{cyc, o_k, o_i});
           o_i++;
           if (o_i == NB * D) begin o_st = 2; o_t = cyc + 1 + d_out() / 4; end
         end
      2: if (cyc >= o_t) begin
           hd_free <= 1'b1;
           n_out++;
           last_progress = cyc;
           o_st = 0;
         end
      default: ;
    endcase
  endtask

  // ---------------------------------------------------------------------------------------------
  // monitor (negedge of cycle cyc)
  // ---------------------------------------------------------------------------------------------
  task automatic mon_read(int c);
    int k, it, L, g, j, col, w, dc;
    bit isllr = dut.llr_re, spec, fl;
    rh[hm(c)].v = 0;
    if (!dut.r_re) begin
      if (dut.llr_re || dut.app_re) c_rd.fail($sformatf("cycle %0d: LLR/APP read without R read", c));
      return;
    end
    if (dut.llr_re && dut.app_re) c_rd.fail($sformatf("cycle %0d: LLR and APP read together", c));
    if (!rp_new && rp_spec && isllr) begin
      // the core stopped the codeword: its speculative iteration is dropped, this read starts the next one
      rp_new = 1; rp_spec = 0; rp_k++;
    end
    if (rp_new) begin
      if (rp_k >= nfr) begin c_rd.fail($sformatf("cycle %0d: read of codeword %0d beyond the %0d frames", c, rp_k, nfr)); return; end
      if (!isllr) c_rd.fail($sformatf("cycle %0d: first read of codeword %0d not from the LLR buffer", c, rp_k));
      golden_start(rp_k, c);
      rp_it = 1; rp_L = 0; rp_g = 0; rp_j = 0; rp_new = 0;
      n_started++;
      last_progress = c;
    end
    k = rp_k; it = rp_it; L = rp_L; g = rp_g; j = rp_j; spec = rp_spec;
    dc  = LAYER_DC[L];
    col = RD_COL[LAYER_BASE[L] + j];
    w   = col * D + word_of(L, col, g);
    fl  = (it == 1) && (FIRST_L[col] == L);
    if (!spec) begin
      bit bad = (isllr !== fl) || (dut.r_raddr !== R_AW'((LAYER_BASE[L] + j) * D + g));
      if (fl) bad |= (dut.llr_raddr !== HAW'((k % 2) * NB * D + w));
      else    bad |= (dut.app_raddr !== APP_AW'(w));
      if (bad) c_rd.fail($sformatf("cycle %0d: read cw %0d it %0d layer %0d g %0d slot %0d col %0d: llr %0d app %0d addr %0d/%0d r %0d, exp src %0d word %0d",
                         c, k, it, L, g, j, col, dut.llr_re, dut.app_re, dut.llr_raddr, dut.app_raddr, dut.r_raddr, fl, w));
      else c_rd.pass();
      if (L == 0 && g == 0 && j == 0) it_start[longint'(k) * 64 + it] = c;
    end else begin
      if (isllr) c_rd.fail($sformatf("cycle %0d: LLR read in a speculative iteration", c));
      n_spec++;
    end
    rh[hm(c)] = '{1'b1, spec, (j == dc - 1), k, it, L, g, j};
    n_reads++;
    // advance
    if (j < dc - 1) rp_j++;
    else begin
      rp_j = 0;
      if (g < D - 1) rp_g++;
      else begin
        rp_g = 0;
        if (L < MB - 1) rp_L++;
        else begin
          rp_L = 0;
          if (it == 1 && !spec) rd_last_it1_t = c;
          if (spec) c_rd.fail($sformatf("cycle %0d: speculative iteration %0d of cw %0d read completely", c, it, k));
          if (it < gc[k].iters) rp_it++;
          else if (it < gc[k].itmax) begin rp_it++; rp_spec = 1; end
          else begin rp_new = 1; rp_spec = 0; rp_k++; end
        end
      end
    end
  endtask

  task automatic mon_lanes(int c);
    rh_t hc = rh[hm(c - A + 1)], hq = rh[hm(c - A)], hu = rh[hm(c - A - 1)];
    shortint li[], ro[], qv[];
    li = new[Z]; ro = new[Z]; qv = new[Z];
    // ---- CNU input (t + A - 1)
    if (dut.cnu_valid !== hc.v) c_li.fail($sformatf("cycle %0d: cnu_valid %0d, expected %0d", c, dut.cnu_valid, hc.v));
    else if (hc.v) begin
      bit bad = (dut.mask !== (hc.it == 1)) || (dut.cnu_first !== (hc.j == 0)) || (dut.cnu_last !== hc.last) ||
                (dut.slot !== IDX_W'(hc.j));
      if (bad) c_li.fail($sformatf("cycle %0d: cnu control mask %0d first %0d last %0d slot %0d (it %0d slot %0d)", c,
                         dut.mask, dut.cnu_first, dut.cnu_last, dut.slot, hc.it, hc.j));
      if (!hc.spec) begin
        int nb = 0, u0 = -1;
        tl(hc.k, hc.it, hc.L, G_LI, hc.j, li);
        tl(hc.k, hc.it, hc.L, G_ROLD, hc.j, ro);
        for (int u = 0; u < P; u++) begin
          int ch = hc.g + D * u;
          int a = $signed(dut.a_sh[u*W_A +: W_A]);
          int r = $signed(dut.rold_q[SH_PIPE-1][u*W_M +: W_M]);
          if (a != li[ch] || (hc.it > 1 && r != ro[ch]) || (hc.it == 1 && ro[ch] != 0)) begin nb++; if (u0 < 0) u0 = u; end
        end
        n_lane_vals += 2 * P;
        if (nb != 0 || bad) begin
          if (nb != 0) begin
            int ch = hc.g + D * u0;
            c_li.fail($sformatf("cycle %0d: cw %0d it %0d layer %0d g %0d slot %0d: %0d lanes differ, lane %0d a %0d rold %0d, golden LI %0d ROLD %0d",
                      c, hc.k, hc.it, hc.L, hc.g, hc.j, nb, u0, $signed(dut.a_sh[u0*W_A +: W_A]),
                      $signed(dut.rold_q[SH_PIPE-1][u0*W_M +: W_M]), li[ch], ro[ch]));
          end
        end else c_li.pass();
      end else if (!bad) c_li.pass();
    end
    // ---- Q ring write (t + A)
    if (dut.q_we !== hq.v) c_q.fail($sformatf("cycle %0d: q_we %0d, expected %0d", c, dut.q_we, hq.v));
    else if (hq.v && !hq.spec) begin
      int nb = 0, u0 = -1;
      tl(hq.k, hq.it, hq.L, G_LI, hq.j, li);
      tl(hq.k, hq.it, hq.L, G_ROLD, hq.j, ro);
      tl(hq.k, hq.it, hq.L, G_Q, hq.j, qv);
      for (int u = 0; u < P; u++) begin
        int ch = hq.g + D * u;
        logic [W_QE-1:0] e = dut.q_new[u*W_QE +: W_QE];
        int d = $signed(e[W_A:0]);
        if (d != li[ch] - ro[ch] || e[W_A+1] !== (li[ch] < 0) || sat(d, MMAX) != qv[ch]) begin nb++; if (u0 < 0) u0 = u; end
      end
      n_lane_vals += 2 * P;
      if (nb != 0) c_q.fail($sformatf("cycle %0d: Q entry cw %0d it %0d layer %0d g %0d slot %0d: %0d lanes differ (lane %0d)", c,
                       hq.k, hq.it, hq.L, hq.g, hq.j, nb, u0));
      else c_q.pass();
    end
    // ---- CNU result (last read + A + 1)
    if (dut.res_valid !== (hu.v && hu.last)) c_cn.fail($sformatf("cycle %0d: res_valid %0d, expected %0d", c, dut.res_valid, hu.v && hu.last));
    else if (hu.v && hu.last && !hu.spec) begin
      shortint f1[], f2[];
      byte idx[], sg[], par[];
      int nb = 0, u0 = -1;
      f1 = new[Z]; f2 = new[Z]; idx = new[Z]; sg = new[Z]; par = new[Z];
      if (gd_tr_cn(gx[hu.k % 2], hu.it - 1, hu.L, f1, f2, idx, sg) <= 0 || gd_tr_par(gx[hu.k % 2], hu.it - 1, hu.L, par) <= 0)
        $fatal(1, "TB_GOLDEN gd_tr_cn/par cw %0d it %0d layer %0d", hu.k, hu.it, hu.L);
      if (gx_own[hu.k % 2] != hu.k) $fatal(1, "TB_GOLDEN context of cw %0d reused", hu.k);
      for (int u = 0; u < P; u++) begin
        int ch = hu.g + D * u;
        if (int'(dut.res_f1[u*W_F +: W_F]) != f1[ch] || int'(dut.res_f2[u*W_F +: W_F]) != f2[ch] ||
            int'(dut.res_idx[u*IDX_W +: IDX_W]) != int'(idx[ch]) || dut.res_sgn[u] !== sg[ch][0] ||
            dut.res_par[u] !== par[ch][0]) begin nb++; if (u0 < 0) u0 = u; end
      end
      n_lane_vals += 5 * P;
      if (nb != 0) begin
        int ch = hu.g + D * u0;
        c_cn.fail($sformatf("cycle %0d: CNU result cw %0d it %0d layer %0d g %0d: %0d lanes differ, lane %0d f1 %0d f2 %0d idx %0d sgn %0d par %0d, golden %0d %0d %0d %0d %0d",
                  c, hu.k, hu.it, hu.L, hu.g, nb, u0, dut.res_f1[u0*W_F +: W_F], dut.res_f2[u0*W_F +: W_F],
                  dut.res_idx[u0*IDX_W +: IDX_W], dut.res_sgn[u0], dut.res_par[u0], f1[ch], f2[ch], idx[ch], sg[ch], par[ch]));
      end else c_cn.pass();
    end
  endtask

  task automatic mon_write(int c);
    int k, it, L, g, i, col, rp, w, kr;
    shortint lo[], rn[], li[];
    bit bad;
    if (!(dut.app_we || dut.r_we || dut.hd_we)) return;
    if (!(dut.app_we && dut.r_we && dut.hd_we)) c_wr.fail($sformatf("cycle %0d: write enables differ", c));
    k = wp_k; it = wp_it; L = wp_L; g = wp_g; i = wp_i;
    if (k >= gc.size()) begin c_wr.fail($sformatf("cycle %0d: write of codeword %0d not started", c, k)); return; end
    col = WR_COL[LAYER_BASE[L] + i];
    rp  = WR_RPOS[LAYER_BASE[L] + i];
    w   = col * D + word_of(L, col, g);
    kr  = krot_of(L, col, g);
    bad = (RD_COL[LAYER_BASE[L] + rp] != col) || (dut.app_waddr !== APP_AW'(w)) ||
          (dut.r_waddr !== R_AW'((LAYER_BASE[L] + rp) * D + g)) ||
          (dut.hd_waddr !== HAW'((k % 2) * NB * D + w));
    if (bad) c_wr.fail($sformatf("cycle %0d: write cw %0d it %0d layer %0d g %0d op %0d col %0d: app %0d r %0d hd %0d, exp word %0d rpos %0d",
                       c, k, it, L, g, i, col, dut.app_waddr, dut.r_waddr, dut.hd_waddr, w, rp));
    else c_wr.pass();
    lo = new[Z]; rn = new[Z]; li = new[Z];
    tl(k, it, L, G_LO, rp, lo);
    tl(k, it, L, G_RNEW, rp, rn);
    tl(k, it, L, G_LI, rp, li);
    begin
      int nb = 0, u0 = -1;
      for (int u = 0; u < P; u++) begin
        int ch = g + D * u, uw = (u + kr) % P;
        bit hh = (lo[ch] < 0);
        if ($signed(dut.app_o[u*W_A +: W_A]) != lo[ch] || $signed(dut.rnew[u*W_M +: W_M]) != rn[ch] ||
            dut.h[u] !== hh || dut.dlt[u] !== (hh ^ (li[ch] < 0)) ||
            $signed(dut.app_wdata[uw*W_A +: W_A]) != lo[ch] || dut.hd_wdata[uw] !== hh) begin nb++; if (u0 < 0) u0 = u; end
      end
      n_lane_vals += 4 * P;
      if (nb != 0) begin
        int ch = g + D * u0;
        c_lo.fail($sformatf("cycle %0d: VNU / write data cw %0d it %0d layer %0d g %0d col %0d rpos %0d: %0d lanes differ, lane %0d app %0d rnew %0d h %0d dlt %0d, golden LO %0d RNEW %0d LI %0d",
                  c, k, it, L, g, col, rp, nb, u0, $signed(dut.app_o[u0*W_A +: W_A]), $signed(dut.rnew[u0*W_M +: W_M]),
                  dut.h[u0], dut.dlt[u0], lo[ch], rn[ch], li[ch]));
      end else c_lo.pass();
    end
    n_writes++;
    last_progress = c;
    // advance; iteration end
    if (i < LAYER_DC[L] - 1) wp_i++;
    else begin
      wp_i = 0;
      if (g < D - 1) wp_g++;
      else begin
        wp_g = 0;
        if (L < MB - 1) wp_L++;
        else begin
          itx_c x = new;
          int st[4];
          byte sv[];
          wp_L = 0;
          x.k = k; x.it = it; x.w_t = c;
          x.app = new[NV]; x.hard = new[NV]; sv = new[MB * Z];
          if (gd_tr_iter(gx[k % 2], it - 1, x.app, x.hard) <= 0 || gd_tr_etb(gx[k % 2], it - 1, st) != 0)
            $fatal(1, "TB_GOLDEN gd_tr_iter/etb cw %0d it %0d", k, it);
          x.nun = gd_syndrome_vec(gx[k % 2], x.hard, sv);
          x.sz  = (x.nun == 0);
          x.etb = (st[0] != 0) && (st[1] == 0);
          x.hc  = st[3];
          mem_q.push_back(x); dec_q.push_back(x); ns_q.push_back(x);
          n_iters++;
          if (it == gc[k].iters) begin wp_k++; wp_it = 1; end
          else wp_it++;
        end
      end
    end
  endtask

  // APP RAM and the hard half after the last write of an iteration
  task automatic mon_mem(int c);
    while (mem_q.size() > 0 && mem_q[0].w_t == c - 1) begin
      itx_c x = mem_q.pop_front();
      int na = 0, nh = 0, w0 = -1;
      for (int wi = 0; wi < NB * D; wi++) begin
        logic [P*W_A-1:0] aw = dut.u_app.mem[wi];
        logic [P-1:0]     hw = dut.u_hd.mem[(x.k % 2) * NB * D + wi];
        for (int u = 0; u < P; u++) begin
          int v = var_of(wi, u);
          if ($signed(aw[u*W_A +: W_A]) != x.app[v]) begin na++; if (w0 < 0) w0 = wi; end
          if (hw[u] !== x.hard[v][0]) begin nh++; if (w0 < 0) w0 = wi; end
        end
      end
      n_lane_vals += 2 * NV;
      if (na != 0 || nh != 0) c_mem.fail($sformatf("cycle %0d: end of cw %0d iteration %0d: APP %0d / hard %0d values differ (first word %0d)",
                                        c, x.k, x.it, na, nh, w0));
      else c_mem.pass();
    end
  endtask

  task automatic mon_dec(int c);
    // decision
    if (dut.et_dec) begin
      if (dec_q.size() == 0) c_dec.fail($sformatf("cycle %0d: decision without an iteration end", c));
      else begin
        itx_c x = dec_q.pop_front();
        gcw_c g = gc[x.k];
        bit stop = (g.mode == 1) ? x.sz : (g.mode == 2) ? x.etb : 1'b0;
        bit fin  = (x.it >= g.itmax) || stop;
        if (c != x.w_t + ET_LAT || dut.synd_zero !== x.sz || dut.etb_ok !== x.etb || dut.et_stop !== stop ||
            dut.hchg !== HCHG_W'(x.hc) || dut.et_mode !== 2'(g.mode))
          c_dec.fail($sformatf("cycle %0d: decision cw %0d it %0d (last write %0d): synd_zero %0d etb_ok %0d stop %0d hchg %0d mode %0d, exp %0d %0d %0d %0d %0d",
                     c, x.k, x.it, x.w_t, dut.synd_zero, dut.etb_ok, dut.et_stop, dut.hchg, dut.et_mode, x.sz, x.etb, stop, x.hc, g.mode));
        else c_dec.pass();
        if (fin != (x.it == g.iters))
          c_dec.fail($sformatf("cycle %0d: cw %0d iteration %0d final %0d, golden iterations %0d", c, x.k, x.it, fin, g.iters));
        if (fin) begin
          g.dec_t = c;
          res_q.push_back(x.k);
          res_t.push_back(c + RES_LAT);
          if (x.it < g.itmax) n_stop++; else n_cap++;
        end
      end
    end
    // nunsat
    if (dut.ns_valid) begin
      if (ns_q.size() == 0) c_ns.fail($sformatf("cycle %0d: nunsat_valid without an iteration end", c));
      else begin
        itx_c x = ns_q.pop_front();
        if (c != x.w_t + ET_LAT + NS_LAT || dut.nunsat !== NUNSAT_W'(x.nun))
          c_ns.fail($sformatf("cycle %0d: nunsat cw %0d it %0d %0d, expected %0d at cycle %0d", c, x.k, x.it, dut.nunsat, x.nun, x.w_t + ET_LAT + NS_LAT));
        else c_ns.pass();
      end
    end
    // codeword result
    if (cw_done) begin
      if (res_q.size() == 0) c_res.fail($sformatf("cycle %0d: unexpected cw_done", c));
      else begin
        int k = res_q.pop_front(), t = res_t.pop_front();
        gcw_c g = gc[k];
        if (c != t || st_iters !== ITER_W'(g.iters) || st_ok !== g.ok[0] || st_nunsat !== NUNSAT_W'(g.synd) ||
            st_hchg !== HCHG_W'(g.hchg) || st_half !== 1'(k % 2))
          c_res.fail($sformatf("cycle %0d: result cw %0d (%s): iters %0d ok %0d nunsat %0d hchg %0d half %0d at %0d, golden %0d %0d %0d %0d %0d at %0d",
                     c, k, g.tag, st_iters, st_ok, st_nunsat, st_hchg, st_half, c, g.iters, g.ok, g.synd, g.hchg, k % 2, t));
        else c_res.pass();
        g.done_t = c;
        n_done++;
        last_progress = c;
        outq.push_back(k);
      end
    end else if (res_t.size() > 0 && res_t[0] < c) begin
      c_res.fail($sformatf("cycle %0d: cw_done of cw %0d missing (due %0d)", c, res_q[0], res_t[0]));
      void'(res_q.pop_front()); void'(res_t.pop_front());
    end
  endtask

  task automatic mon_out(int c);
    while (orq.size() > 0 && orq[0].t == c - 1) begin
      ord_t o = orq.pop_front();
      int nb = 0, col = o.wi / D;
      int exp_sh = (Z - SHIFT[last_l(col)][col]) % Z;
      for (int u = 0; u < P; u++) if (hd_rdata[u] !== gc[o.k].hard[var_of(o.wi, u)][0]) nb++;
      n_lane_vals += P;
      if (nb != 0 || un_sh !== LZ'(exp_sh))
        c_out.fail($sformatf("cycle %0d: output cw %0d word %0d: %0d bits differ, un_sh %0d exp %0d", c, o.k, o.wi, nb, un_sh, exp_sh));
      else c_out.pass();
    end
  endtask

  task automatic monitor();
    int c = cyc;
    mon_read(c);
    mon_lanes(c);
    mon_write(c);
    mon_mem(c);
    mon_dec(c);
    mon_out(c);
    // LLR release: the cycle after the last iteration-1 read; frees half rel_cnt mod 2
    if (llr_rel) begin
      if (rd_last_it1_t != c - 1) c_cred.fail($sformatf("cycle %0d: llr_rel, last iteration-1 read at %0d", c, rd_last_it1_t));
      else c_cred.pass();
      lh_free[rel_cnt % 2] = 1;
      rel_cnt++;
    end else if (rd_last_it1_t == c - 1) c_cred.fail($sformatf("cycle %0d: no llr_rel after the last iteration-1 read", c));
    if (in_wait) n_inwait++;
    if (hd_wait) n_hdwait++;
  endtask

  // ---------------------------------------------------------------------------------------------
  // frame generation
  // ---------------------------------------------------------------------------------------------
  // frame whose golden iteration count (ET-A, cap 20) is n < 20: random codeword, |LLR| uniform 1..CHMAX, nw
  // wrong signs at random positions; nw adapts (up when the frame needs fewer iterations, down otherwise)
  int filt_nw[int];
  task automatic filt_frame(int n, ref byte l[]);
    int tries = 0, nw = filt_nw.exists(n) ? filt_nw[n] : 1;
    chandle g = gx[0];
    fr_cfg(g, W_CH, W_M, W_A, NMS_NUM, 20, 1, AUPD);
    forever begin
      byte cw[], h[];
      int it, sy, ok;
      fr_cw(g, cw);
      l = new[NV]; h = new[NV];
      foreach (l[i]) l[i] = byte'((cw[i] ? -1 : 1) * $urandom_range(1, CHMAX));
      for (int e = 0; e < nw; e++) begin int p = $urandom_range(NV - 1); l[p] = -l[p]; end
      ok = gd_decode(g, l, h, it, sy);
      tries++;
      if (ok == 1 && it == n) break;
      if (ok == 1 && it < n) nw++;
      else if (nw > 0) nw--;
      if (tries > 50000) $fatal(1, "TB_CFG no frame with %0d iterations in %0d tries", n, tries);
    end
    filt_nw[n] = nw;
  endtask

  // +EV=<model/build/rom/ev_*.txt>: frames from the scenario's codeword list (Ne: golden ET-A stop after N
  // iterations, cap 20; Nm: 20 % wrong signs, cap N, mode ET-A or none as the scenario's ET), and the codeword
  // start / decision cycles of the schedule reference model (C lines) for the comparison at the end
  int ev_start[$], ev_dec[$];
  task automatic ev_frames(string path);
    int fd = $fopen(path, "r");
    string line;
    int evD = -1, evA = -1, evET = -1, evLAT = -1, evQD = -1, x, y, z;
    string sx;
    if (fd == 0) $fatal(1, "TB_FILE cannot open event list %s", path);
    while ($fgets(line, fd)) begin
      if (line.len() > 12 && line.substr(0, 9) == "# scenario") begin
        int i0 = 0;
        for (int i = 0; i + 3 < line.len(); i++) if (line.substr(i, i + 2) == " D ") begin i0 = i; break; end
        if ($sscanf(line.substr(i0, line.len() - 1), " D %d (P %d, storage %s L %d (A %d, B %d) ET %d ET_LAT %d QD %d",
                    evD, x, sx, y, evA, z, evET, evLAT, evQD) != 9)
          $fatal(1, "TB_FILE cannot parse scenario line: %s", line);
        if (evD != D || evA != A || evLAT != ET_LAT || evQD != QD)
          $fatal(1, "TB_CFG scenario D %0d A %0d ET_LAT %0d QD %0d, TB D %0d A %0d ET_LAT %0d QD %0d", evD, evA, evLAT, evQD, D, A, ET_LAT, QD);
      end else if (line.len() > 13 && line.substr(0, 12) == "# codewords (") begin
        string tok = "";
        int i0 = 0;
        for (int i = 0; i < line.len(); i++) if (line[i] == ":") begin i0 = i + 1; break; end
        for (int i = i0; i <= line.len(); i++) begin
          byte ch = (i < line.len()) ? line[i] : " ";
          if (ch == " " || ch == "\n" || ch == "\t") begin
            if (tok.len() > 0) begin
              int n = tok.substr(0, tok.len() - 2).atoi();
              byte l[];
              if (tok[tok.len() - 1] == "e") begin
                filt_frame(n, l);
                add_frame(l, 20, 1, $sformatf("ev%0de", n));
              end else begin
                fr_rnd(gx[0], CHMAX, 200, l);
                add_frame(l, n, (evET != 0) ? 1 : 0, $sformatf("ev%0dm", n));
              end
              tok = "";
            end
          end else tok = {tok, string'(ch)};
        end
      end else if (line.len() > 2 && line.substr(0, 1) == "C ") begin
        int cw, st, lr, lw, dc;
        if ($sscanf(line, "C %d %d %d %d %d", cw, st, lr, lw, dc) != 5) $fatal(1, "TB_FILE bad C line: %s", line);
        ev_start.push_back(st);
        ev_dec.push_back(lw + ET_LAT);   // et_unit decides ET_LAT after the last write (the model's ET-off decision column is the last write)
      end
    end
    $fclose(fd);
    if (ev_start.size() != frames.size()) $fatal(1, "TB_FILE %0d C lines for %0d codewords", ev_start.size(), frames.size());
    $display("event list %s: %0d codewords, ET %0d", path, frames.size(), evET);
  endtask

  task automatic build_frames(int kind);
    int nch = 4, nrf = 4, nfilt = 0, filtn = 3, nnoe = 0, nnoise = 0, shuf = 0, maxf = 0;
    int unsigned chseed = 32'h4E34;
    string tlc = "../../data/params/tlc_cui2021.txt";
    chandle g = gx[0];
    void'($value$plusargs("NCH=%d", nch));
    void'($value$plusargs("NRF=%d", nrf));
    void'($value$plusargs("NFILT=%d", nfilt));
    void'($value$plusargs("FILTN=%d", filtn));
    void'($value$plusargs("NNOE=%d", nnoe));
    void'($value$plusargs("NNOISE=%d", nnoise));
    void'($value$plusargs("CHSEED=%d", chseed));
    void'($value$plusargs("TLC=%s", tlc));
    void'($value$plusargs("SHUF=%d", shuf));
    void'($value$plusargs("MAXF=%d", maxf));
    if (kind & 1) for (int k = 0; k < N_SAT; k++) begin
      byte l[]; int it, et; string tag;
      tag = fr_dir(g, FK_SAT, k, CHMAX, l, it, et);
      add_frame(l, it, et, tag);
    end
    if ((kind & 2) && MB >= 8) for (int k = 0; k < N_DEG2; k++) begin
      byte l[]; int it, et; string tag;
      tag = fr_dir(g, FK_DEG2, k, CHMAX, l, it, et);
      add_frame(l, it, et, tag);
    end
    if (kind & 4) begin
      chandle ch[4];
      real alpha[4] = '{2.15, 2.6, 3.4, 2.6};
      int  lev[4] = '{7, 7, 7, 1};
      for (int i = 0; i < 4; i++) begin
        ch[i] = gd_ch_open(tlc, 30, 3000, alpha[i], 0, 15, 2.0, lev[i], 2, W_CH, 3.0, CHMAX < 15 ? CHMAX : 15);
        if (ch[i] == null) $fatal(1, "DPI_OPEN channel %s", tlc);
      end
      for (int f = 0; f < nch; f++) begin
        byte u[], cw[], q[], l[];
        frame_c fr = new;
        u = new[gd_info(g, G_K)]; cw = new[NV]; q = new[NV]; l = new[NV];
        void'(gd_frame(g, ch[f % 4], chseed, longint'(f), 0, u, cw, q, l));
        rand_cfg(fr);
        add_frame(l, fr.itmax, fr.mode, $sformatf("ch%0d", f));
      end
      foreach (ch[i]) gd_ch_close(ch[i]);
    end
    if (kind & 8) for (int f = 0; f < nrf; f++) begin
      byte l[];
      frame_c fr = new;
      fr_rnd(g, CHMAX, $urandom_range(1) ? $urandom_range(10) : $urandom_range(60), l);
      rand_cfg(fr);
      add_frame(l, fr.itmax, fr.mode, $sformatf("rnd%0d", f));
    end
    if (kind & 48) begin
      // all single (16) / double (32) errors on random codewords, hard +-a with a = CHMAX, 7, 2 in turn
      int mags[3] = '{CHMAX, 7, 2};
      int f = 0;
      for (int p = 0; p < NV; p++) for (int q = p; q < NV; q++) begin
        bit single = (q == p);
        if ((single && (kind & 16)) || (!single && (kind & 32))) begin
          byte cw[], l[];
          frame_c fr = new;
          fr_cw(g, cw);
          l = new[NV];
          hard_llr(cw, mags[f % 3], l);
          l[p] = -l[p];
          if (!single) l[q] = -l[q];
          rand_cfg(fr);
          add_frame(l, fr.itmax, fr.mode, single ? $sformatf("e1_%0d", p) : $sformatf("e2_%0d_%0d", p, q));
          f++;
        end
      end
    end
    if (kind & 64) for (int m = 0; m < 3; m++) begin
      byte cw[], l[];
      fr_cw(g, cw);
      l = new[NV];
      foreach (l[i]) l[i] = 0;
      add_frame(l, 6, m, $sformatf("erasure_m%0d", m));
      hard_llr(cw, 1, l);
      add_frame(l, 6, m, $sformatf("all1_m%0d", m));
      hard_llr(cw, CHMAX, l);
      add_frame(l, 6, m, $sformatf("allmax_m%0d", m));
    end
    if (kind & 128) for (int f = 0; f < nfilt; f++) begin
      byte l[];
      filt_frame(filtn, l);
      add_frame(l, 20, 1, $sformatf("filt%0d", f));
    end
    if (kind & 256) for (int f = 0; f < nnoe; f++) begin
      byte cw[], l[];
      frame_c fr = new;
      fr_cw(g, cw);
      l = new[NV];
      hard_llr(cw, CHMAX, l);
      rand_cfg(fr);
      add_frame(l, fr.itmax, fr.mode, $sformatf("noe%0d", f));
    end
    if (kind & 512) for (int f = 0; f < nnoise; f++) begin
      byte l[];
      frame_c fr = new;
      fr_rnd(g, CHMAX, 200, l);
      rand_cfg(fr);
      add_frame(l, fr.itmax, fr.mode, $sformatf("noise%0d", f));
    end
    begin
      string ev = "";
      if ($value$plusargs("EV=%s", ev)) ev_frames(ev);
    end
    if (shuf) frames.shuffle();
    if (maxf > 0 && frames.size() > maxf) frames = frames[0 : maxf - 1];
    nfr = frames.size();
  endtask

  // ---------------------------------------------------------------------------------------------
  // cycle report and closed forms
  // ---------------------------------------------------------------------------------------------
  task automatic cycle_report();
    int sp[int], lat_ok = 0, per_ok = 0, nchk = 0;
    bit chk = closed && D == 1 && ET_LAT == 3 && SH_PIPE == 1 && QD == 64 && prof == 0;
    int exp_it = (D == 1) ? 276 : (D == 2) ? 549 : (D == 4) ? 1095 : -1;
    if (closed && !(ET_LAT == 3 && SH_PIPE == 1 && QD == 64 && prof == 0))
      c_cyc.fail("closed forms need ET_LAT 3, SH_PIPE 1, QD 64, PROF 0");
    for (int k = 0; k < gc.size(); k++) begin
      gcw_c g = gc[k];
      int N = g.iters, lat = g.dec_t - g.start_t + 1, per = (k + 1 < gc.size()) ? gc[k + 1].start_t - g.start_t : -1;
      bit cap = (N == g.itmax);
      // closed forms of ip1_arch.md 6.5 exist for the m128 base matrix (m128, s32), P = Z, ET on
      bit cf = (MB == 8 && NB == 72 && D == 1 && g.mode != 0);
      int elat = cf ? 276 * N + 40 : -1, eper = cf ? (cap ? 276 * N : 276 * N + 40) : -1;
      if (k < 40 || (chk && cf && (lat != elat || (per >= 0 && per != eper))))
        $display("CYC cw %0d %s mode %0d cap %0d iters %0d %s: start %0d decision %0d done %0d | latency %0d period %0d | closed form latency %0d period %0d",
                 k, g.tag, g.mode, g.itmax, N, cap ? "cap" : "stop", g.start_t, g.dec_t, g.done_t, lat, per, elat, eper);
      // closed forms (ip1_arch.md 6.5) where they hold: ET stop after idle or after an ET-stopped codeword (latency and
      // period), a cap codeword after idle (latency). After a cap codeword the tail of its last iteration delays the
      // next codeword's writes (reference model m128_mix cw 3: 605 = 592 + 13), and a cap codeword's period is
      // 276 N only in the model's steady state; both are checked cycle by cycle with +EV instead
      if (chk && cf && (k == 0 || (!cap && gc[k - 1].iters < gc[k - 1].itmax))) begin
        nchk++;
        if (lat != elat) c_cyc.fail($sformatf("cw %0d latency %0d, closed form %0d", k, lat, elat)); else begin c_cyc.pass(); lat_ok++; end
        if (per >= 0 && !cap) begin
          if (per != eper) c_cyc.fail($sformatf("cw %0d period %0d, closed form %0d", k, per, eper)); else begin c_cyc.pass(); per_ok++; end
        end
      end
      if (ev_start.size() > 0) begin
        if (g.start_t - gc[0].start_t != ev_start[k] || g.dec_t - gc[0].start_t != ev_dec[k])
          c_ev.fail($sformatf("cw %0d start %0d decision %0d (relative), reference model %0d %0d", k,
                    g.start_t - gc[0].start_t, g.dec_t - gc[0].start_t, ev_start[k], ev_dec[k]));
        else c_ev.pass();
      end
      // iteration spacing (iterations >= 2, not the last codeword's tail)
      for (int it = 2; it < N; it++) begin
        longint a = longint'(k) * 64 + it, b = a + 1;
        if (it_start.exists(a) && it_start.exists(b)) begin
          int s = it_start[b] - it_start[a];
          if (sp.exists(s)) sp[s]++; else sp[s] = 1;
        end
      end
    end
    $display("CYCLES closed-form codewords checked %0d: latency ok %0d, period ok %0d", nchk, lat_ok, per_ok);
    foreach (sp[s]) $display("CYCLES iteration spacing (it >= 2) %0d cycles: %0d times (steady-state closed form %0d)", s, sp[s], exp_it);
  endtask

  // ---------------------------------------------------------------------------------------------
  // main
  // ---------------------------------------------------------------------------------------------
  bit active = 0, seeded_p = 0, seeded_n = 0;
  always @(posedge clk) if (active) begin
    if (!seeded_p) begin process::self().srandom(seed * 2 + 1); seeded_p = 1; end
    cyc++;
    drive();
  end
  always @(negedge clk) if (active && rst_n) begin
    if (!seeded_n) begin process::self().srandom(seed * 2 + 2); seeded_n = 1; end
    monitor();
  end

  initial begin
    automatic int kind = 12, maxcyc = 0;
    automatic string dir = "../../model/code";
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("KIND=%d", kind));
    void'($value$plusargs("PROF=%d", prof));
    void'($value$plusargs("ETM=%d", etm));
    void'($value$plusargs("ITMAX=%d", itmax_f));
    void'($value$plusargs("ITHI=%d", ithi));
    void'($value$plusargs("CLOSED=%d", closed));
    void'($value$plusargs("CODE_DIR=%s", dir));
    void'($value$plusargs("MAXCYC=%d", maxcyc));
    if (D * P != Z) $fatal(1, "P=%0d does not divide Z=%0d", P, Z);
    gx[0] = fr_open(dir);
    gx[1] = fr_open(dir);
    build_frames(kind);
    $display("tb_ldpc_dec_core: code %s Z %0d P %0d D %0d QD %0d SH_PIPE %0d ET_LAT %0d format (%0d,%0d,%0d) NMS %0d/16 AUPD %0d, seed %0d kind %0d prof %0d etm %0d itmax %0d, frames %0d",
             CODE_NAME, Z, P, D, QD, SH_PIPE, ET_LAT, W_CH, W_M, W_A, NMS_NUM, AUPD, seed, kind, prof, etm, itmax_f, nfr);
    if (nfr == 0) $fatal(1, "TB_CFG no frames");
    repeat (3) @(posedge clk);
    #2 rst_n = 1'b0;
    repeat (2) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    active = 1;
    if (maxcyc == 0) maxcyc = 200000000;
    while ((n_done < nfr || n_out < nfr) && cyc < maxcyc && cyc - last_progress < 50000) @(posedge clk);
    if (n_done < nfr || n_out < nfr)
      c_prog.fail($sformatf("only %0d of %0d codewords done (%0d output) after %0d cycles (last progress %0d)", n_done, nfr, n_out, cyc, last_progress));
    else c_prog.pass();
    repeat (20) @(posedge clk);
    if (dec_q.size() != 0 || ns_q.size() != 0 || res_q.size() != 0 || mem_q.size() != 0)
      c_prog.fail($sformatf("expectations left at the end: decisions %0d nunsat %0d results %0d mem %0d", dec_q.size(), ns_q.size(), res_q.size(), mem_q.size()));
    if (busy) c_prog.fail("busy_o at the end");
    cycle_report();
    begin
      automatic int nok = 0, sit = 0;
      foreach (gc[k]) begin nok += gc[k].ok; sit += gc[k].iters; end
      $display("STATS codewords %0d (ok %0d, ET stop %0d, cap %0d), iterations %0d, reads %0d (speculative %0d), writes %0d, lane values compared %0d, cycles %0d, in_wait %0d, hd_wait %0d",
               n_done, nok, n_stop, n_cap, sit, n_reads, n_spec, n_writes, n_lane_vals, cyc, n_inwait, n_hdwait);
    end
    begin
      automatic tb_checker l[$] = '{c_rd, c_li, c_q, c_cn, c_wr, c_lo, c_mem, c_dec, c_ns, c_res, c_out, c_cred, c_prog};
      if (closed) l.push_back(c_cyc);
      if (ev_start.size() > 0) l.push_back(c_ev);
      void'(tb_final_report(l));
    end
    gd_close(gx[0]);
    gd_close(gx[1]);
    if (vt_fd != 0) begin $fclose(vt_fd); vt_fd = 0; end
    $finish;
  end

  // ---------------------------------------------------------------------------------------------
  // viewer trace (+VTRACE=<file>, N4-9; docs/viewer). Off by default. Observes DUT signals only: it does not
  // drive anything, call the golden model, use a random number or create an object, and it is the last process
  // of the module, so the stimulus, the golden and every check are the same with and without it. One line per
  // event at the negedge of TB cycle cyc (the cycle numbering of the checks and of the CYC lines):
  //   H <key>=<value> ...                 run configuration (first line)
  //   K <k> <tag> <itmax> <mode>          frame k of the run (TB configuration, in decoding order)
  //   Y <c> <go> <new> <ok_new> <ok_sb> <ok_q> <ok_f> <cw> <it> <r> <g> <j> <col> <src_llr> <qptr> <llr_av>
  //     <hd_av> <fbusy> <f_valid> <p_act> <p_wait> <gate_pend> <dec_cnt> <plan> <plan_start> <replan> <p2_load>
  //     <release_def> <qlive hex> <qdef hex> <scoreboard != 0 hex> <busy>      dec_ctrl state, every cycle
  //   C <c> <min a> <max a> <#a<0> <min rold> <max rold> <a of the sample lanes>    cnu_array input (t+A-1)
  //   F <c> <min f1> <max f1> <min f2> <max f2> <#sgn> <#par> <f1,f2,idx of the sample lanes>   CNU result
  //   W <c> <cw> <it> <r> <g> <col> <rpos> <#dlt> <#h> <min app> <max app> <itlast> <cwfirst> <etfirst> <skip>
  //     <app of the sample lanes>         APP / R / hard write (w)
  //   X <c> <cw> <it> <r> <g> <col>      cancelled gated first write (dec_ctrl cancel)
  //   A <c>                               abort ('stop' decision: speculative iteration dropped)
  //   D <c> <stop> <synd_zero> <etb_ok> <hchg> <mode>                      et_unit decision
  //   N <c> <nunsat>                      et_unit nunsat
  //   Z <c> <iters> <ok> <nunsat> <hchg> <half>                            cw_done_o and the result record
  // Hex vectors: bit i = Q slot i / APP word i. Sample lanes: lane s * (P / NSMP), s = 0 .. NSMP-1.
  // ---------------------------------------------------------------------------------------------
  initial if ($value$plusargs("VTRACE=%s", vt_path)) begin
    vt_fd = $fopen(vt_path, "w");
    if (vt_fd == 0) $fatal(1, "TB_FILE cannot open viewer trace %s", vt_path);
  end

  task automatic vt_dump();
    int c = cyc;
    string s;
    if (!vt_hdr) begin
      int kind = 12, etm_v = -1, itmax_v = 0;
      void'($value$plusargs("KIND=%d", kind));
      $fdisplay(vt_fd, "H code=%s Z=%0d P=%0d D=%0d MB=%0d NB=%0d QD=%0d SH_PIPE=%0d A=%0d B=2 ET_LAT=%0d W_CH=%0d W_M=%0d W_A=%0d NMS=%0d AUPD=%0d seed=%0d kind=%0d prof=%0d etm=%0d itmax=%0d frames=%0d nsmp=%0d",
                CODE_NAME, Z, P, D, MB, NB, QD, SH_PIPE, A, ET_LAT, W_CH, W_M, W_A, NMS_NUM, AUPD, seed, kind, prof, etm,
                itmax_f, nfr, NSMP);
      foreach (frames[k]) $fdisplay(vt_fd, "K %0d %s %0d %0d", k, frames[k].tag, frames[k].itmax, frames[k].mode);
      vt_hdr = 1;
    end
    // dec_ctrl state
    begin
      logic [NB*D-1:0] sbm;
      for (int i = 0; i < NB * D; i++) sbm[i] = (dut.u_ctrl.sb_q[i] != 2'd0);
      $fdisplay(vt_fd, "Y %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %h %h %h %0d",
                c, dut.u_ctrl.rd_go, dut.u_ctrl.rd_new_q, dut.u_ctrl.ok_new, dut.u_ctrl.ok_sb, dut.u_ctrl.ok_q,
                dut.u_ctrl.ok_f, dut.u_ctrl.rd_cw_q, dut.u_ctrl.rd_it_q, dut.u_ctrl.rd_r_q, dut.u_ctrl.rd_g_q,
                dut.u_ctrl.rd_j_q, dut.u_ctrl.rom_rcol, dut.u_ctrl.src_llr, dut.u_ctrl.qptr_q, dut.u_ctrl.llr_av_q,
                dut.u_ctrl.hd_av_q, dut.u_ctrl.fbusy_q, dut.u_ctrl.f_valid_q, dut.u_ctrl.p_act_q, dut.u_ctrl.p_wait_q,
                dut.u_ctrl.gate_pend_q, dut.u_ctrl.dec_cnt_q, dut.u_ctrl.plan, dut.u_ctrl.plan_start,
                dut.u_ctrl.replan, dut.u_ctrl.p2_load, dut.u_ctrl.release_def, dut.u_ctrl.qlive_q,
                dut.u_ctrl.qdef_q, sbm, busy);
    end
    // cnu_array input
    if (dut.cnu_valid) begin
      int amin = 1 << 20, amax = -(1 << 20), aneg = 0, rmin = 1 << 20, rmax = -(1 << 20);
      for (int u = 0; u < P; u++) begin
        int a = $signed(dut.a_sh[u*W_A +: W_A]);
        int r = $signed(dut.rold_q[SH_PIPE-1][u*W_M +: W_M]);
        if (a < amin) amin = a;
        if (a > amax) amax = a;
        if (a < 0) aneg++;
        if (r < rmin) rmin = r;
        if (r > rmax) rmax = r;
      end
      s = $sformatf("C %0d %0d %0d %0d %0d %0d", c, amin, amax, aneg, rmin, rmax);
      for (int k = 0; k < NSMP; k++) s = {s, $sformatf(" %0d", $signed(dut.a_sh[(k*(P/NSMP))*W_A +: W_A]))};
      $fdisplay(vt_fd, "%s", s);
    end
    // CNU result
    if (dut.res_valid) begin
      int f1n = 1 << 20, f1x = -1, f2n = 1 << 20, f2x = -1;
      for (int u = 0; u < P; u++) begin
        int f1 = int'(dut.res_f1[u*W_F +: W_F]), f2 = int'(dut.res_f2[u*W_F +: W_F]);
        if (f1 < f1n) f1n = f1;
        if (f1 > f1x) f1x = f1;
        if (f2 < f2n) f2n = f2;
        if (f2 > f2x) f2x = f2;
      end
      s = $sformatf("F %0d %0d %0d %0d %0d %0d %0d", c, f1n, f1x, f2n, f2x, $countones(dut.res_sgn), $countones(dut.res_par));
      for (int k = 0; k < NSMP; k++) begin
        int u = k * (P / NSMP);
        s = {s, $sformatf(" %0d,%0d,%0d", int'(dut.res_f1[u*W_F +: W_F]), int'(dut.res_f2[u*W_F +: W_F]),
                          int'(dut.res_idx[u*IDX_W +: IDX_W]))};
      end
      $fdisplay(vt_fd, "%s", s);
    end
    // write
    if (dut.u_ctrl.wr) begin
      int amin = 1 << 20, amax = -(1 << 20);
      for (int u = 0; u < P; u++) begin
        int a = $signed(dut.app_o[u*W_A +: W_A]);
        if (a < amin) amin = a;
        if (a > amax) amax = a;
      end
      s = $sformatf("W %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d", c, dut.u_ctrl.w.cw, dut.u_ctrl.w.it,
                    dut.u_ctrl.w.r, dut.u_ctrl.w.g, dut.u_ctrl.w.col, dut.u_ctrl.w.rpos, $countones(dut.dlt),
                    $countones(dut.h), amin, amax, dut.u_ctrl.w.itlast, dut.u_ctrl.w.cwfirst, dut.u_ctrl.w.etfirst,
                    dut.u_ctrl.w.skip);
      for (int k = 0; k < NSMP; k++) s = {s, $sformatf(" %0d", $signed(dut.app_o[(k*(P/NSMP))*W_A +: W_A]))};
      $fdisplay(vt_fd, "%s", s);
    end
    if (dut.u_ctrl.cancel)
      $fdisplay(vt_fd, "X %0d %0d %0d %0d %0d %0d", c, dut.u_ctrl.w.cw, dut.u_ctrl.w.it, dut.u_ctrl.w.r, dut.u_ctrl.w.g,
                dut.u_ctrl.w.col);
    if (dut.u_ctrl.abort) $fdisplay(vt_fd, "A %0d", c);
    if (dut.et_dec)
      $fdisplay(vt_fd, "D %0d %0d %0d %0d %0d %0d", c, dut.et_stop, dut.synd_zero, dut.etb_ok, dut.hchg, dut.et_mode);
    if (dut.ns_valid) $fdisplay(vt_fd, "N %0d %0d", c, dut.nunsat);
    if (cw_done) $fdisplay(vt_fd, "Z %0d %0d %0d %0d %0d %0d", c, st_iters, st_ok, st_nunsat, st_hchg, st_half);
  endtask

  always @(negedge clk) if (vt_fd != 0 && active && rst_n) vt_dump();
endmodule
