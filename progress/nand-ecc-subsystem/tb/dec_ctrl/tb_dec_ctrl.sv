// tb_dec_ctrl: dec_ctrl (rtl/l1/dec_ctrl.sv, N4-4) standalone, no datapath. The TB is the core's environment:
// LLR loader (llr_rdy_i / llr_rel_o, two halves), output (cw_done_o / hd_free_i, two hard halves), et_unit
// (one et_dec_i per et_iter_end_o, ET_LAT cycles after it plus an optional extra delay, with et_stop_i), and the
// per-codeword configuration (iter_max_i, et_mode_i, applied before each codeword's first read).
//
// Checks that run in every mode (shadow model, written from docs/spec/ip1_arch.md 6 and the code table only:
// the split read / write order, shifts and other-layer lists are recomputed here from SHIFT, not from the ROM):
//   order     every read is the next read of the golden layered program order (codeword, iteration, layer, check
//             set g, read slot); after the last read of an iteration below the limit the next iteration follows
//             (speculatively), at the limit the next codeword; after a 'stop' decision at cycle d the reads from
//             d+1 on belong to the next codeword. Every write is the next write in program order (write ROM
//             order) of the iterations that are not dropped. Addresses, shifts, source, R address, mask/first/
//             last/slot, ET fields (layer, first, other layers and shifts, iteration end, codeword clear) compared
//   hazard    version model: each APP read sees the write of the layer that precedes it in the golden layered
//             order (previous layer of the column, or the column's last layer in the previous iteration), each R
//             read (iteration > 1) the write of the same layer in the previous iteration, each LLR read the half
//             loaded for its codeword and not released (read-first: writes of the same cycle are not seen)
//   pipeline  src/sh at t+1, CNU controls at t+A-1, Q write at t+A (slot = read count mod QD), Q read at w-B and
//             VNU at w-1 for every write w, et_unit_it_o (iteration tag) and et_par_first_o at t+A+1 after a
//             unit's last read; the tag model toggles whenever the read pointer moves to a new iteration or a
//             'stop' moves it to the next codeword (once per cycle); writes carry the tag of their iteration
//             (et_w_it_o) and their check set (et_set_o); et_mode_o at each decision = the mode of the decided
//             codeword; cw_iters_o with cw_done_o = iterations used (N4-6 interface)
//   Q ring    a Q write never overwrites an entry whose phase-2 read has not happened (overflow); the entry a
//             write consumes (snapshot at its Q read) is the one its read produced
//   F / P2    shadow of the CNU result register F (loaded 2 cycles after the last CNU edge) and P2 (vnu_load_o):
//             every write sees P2 holding its own unit
//   port      no cycle with both an LLR and an APP read (one read port class), one write per cycle by structure
//   credits   LLR half loaded before its codeword starts and not released before its last iteration-1 read; hard
//             half owned by the core when written; cw_done_o order, half and timing (cycle after the decision)
//   progress  every codeword finishes with the expected iteration count (deadlock timeout)
// Event mode (+EV=<model/build/rom/ev_*.txt>): no stalls (LLR ready, output free and ET decision exactly ET_LAT
// after the iteration end); every read and write must match the reference model's event list cycle by cycle
// (t relative to the first read), including Q slots, shifts, rpos, codeword start and done cycles; with +CLOSED=1
// the cycle counts are checked against the closed forms of ip1_arch.md 6.5 / 9.3 (P 128: 273 / 276 per iteration,
// codeword period 276 N + 40 (ET stop) and 276 N (limit), latency 276 N + 40; P 64: 549; P 32: 1,095).
// Random mode (+MODE=1): NCW codewords with random iteration limit, ET mode and stop iteration, random LLR load
// delay, output release delay, ET decision extra delay and run_i drops (+PROF 0 none, 1 moderate, 2 heavy).
// +ITMAX=<n> fixes the limit, +ETM=<0|1|2> fixes the ET mode, +STOP1=1 makes every ET codeword stop at
// iteration 1. +RSTMID=<cycles>: random traffic for that many cycles, reset in the middle of it (asynchronous
// assert), then the event-mode run from scratch.
`timescale 1ns / 1ps
module tb_dec_ctrl;
  import tb_util_pkg::*;
  import ldpc_code_pkg::*;

  parameter int P       = ldpc_code_pkg::Z;
  parameter int QD      = ldpc_pkg::QD;
  parameter int SH_PIPE = ldpc_pkg::SH_PIPE;
  parameter int ET_LAT  = ldpc_pkg::ET_LAT;
  localparam int ITER_W = ldpc_pkg::ITER_W;
  localparam int IDX_W  = ldpc_pkg::IDX_W;
  localparam int D      = (P > 0 && Z % P == 0) ? Z / P : 1;
  localparam int A      = SH_PIPE + 2;
  localparam int B      = 2;
  localparam int L      = A + 1 + B;
  localparam int PW     = (P > 1) ? $clog2(P) : 1;
  localparam int CW     = (NB > 1) ? $clog2(NB) : 1;
  localparam int LW     = (MB > 1) ? $clog2(MB) : 1;
  localparam int NOW    = $clog2(OTH + 1);
  localparam int LLR_AW = $clog2(2 * NB * D);
  localparam int APP_AW = (NB * D > 1) ? $clog2(NB * D) : 1;
  localparam int R_AW   = (E * D > 1) ? $clog2(E * D) : 1;
  localparam int QAW    = (QD > 1) ? $clog2(QD) : 1;
  localparam int HM     = 32;                       // history ring (cycles), > L + 2

  tb_checker c_ord = new("order"), c_hz = new("hazard"), c_pipe = new("pipeline"), c_q = new("qring"),
             c_fp = new("f_p2"), c_port = new("port"), c_cred = new("credits"), c_prog = new("progress"),
             c_evr = new("ev_reads"), c_evw = new("ev_writes"), c_evc = new("ev_cw"), c_cyc = new("closed_form");

  // ---------------------------------------------------------------------------------------------
  // DUT
  // ---------------------------------------------------------------------------------------------
  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic                 run = 1'b0, llr_rdy = 1'b0, hd_free = 1'b0, et_dec = 1'b0, et_stop = 1'b0;
  logic [ITER_W-1:0]    iter_max = '0;
  logic [1:0]           et_mode = '0;
  logic [CW-1:0]        un_a = '0;
  logic                 llr_rel, llr_re, app_re, r_re, src, cnu_valid, cnu_first, cnu_last, mask, q_we, q_re,
                        vnu_load, vnu_valid, app_we, r_we, hd_we, et_w_valid, et_first, et_iter_end, et_cw_clr,
                        et_unit_it, cw_start, cw_done, cw_half, busy, in_wait, hd_wait, et_w_it, et_par_first;
  logic [((D > 1) ? $clog2(D) : 1)-1:0] et_set;
  logic [1:0]           et_mode_o;
  logic [ITER_W-1:0]    cw_iters;
  logic [LLR_AW-1:0]    llr_raddr, hd_waddr;
  logic [APP_AW-1:0]    app_raddr, app_waddr;
  logic [R_AW-1:0]      r_raddr, r_waddr;
  logic [PW-1:0]        sh, wsh;
  logic [IDX_W-1:0]     slot, rpos;
  logic [QAW-1:0]       q_waddr, q_raddr;
  logic [LW-1:0]        et_layer;
  logic [NOW-1:0]       et_noth;
  logic [OTH*LW-1:0]    et_ol;
  logic [OTH*LZ-1:0]    et_osh;
  logic [LZ-1:0]        un_sh;

  dec_ctrl #(.P(P), .QD(QD), .SH_PIPE(SH_PIPE), .ET_LAT(ET_LAT)) dut (
    .clk (clk), .rst_n (rst_n),
    .run_i (run), .iter_max_i (iter_max), .et_mode_i (et_mode),
    .llr_rdy_i (llr_rdy), .llr_rel_o (llr_rel), .hd_free_i (hd_free),
    .llr_re_o (llr_re), .llr_raddr_o (llr_raddr), .app_re_o (app_re), .app_raddr_o (app_raddr),
    .r_re_o (r_re), .r_raddr_o (r_raddr), .src_o (src), .sh_o (sh),
    .cnu_valid_o (cnu_valid), .cnu_first_o (cnu_first), .cnu_last_o (cnu_last), .mask_o (mask), .slot_o (slot),
    .q_we_o (q_we), .q_waddr_o (q_waddr), .q_re_o (q_re), .q_raddr_o (q_raddr), .vnu_load_o (vnu_load),
    .vnu_valid_o (vnu_valid), .rpos_o (rpos),
    .app_we_o (app_we), .app_waddr_o (app_waddr), .r_we_o (r_we), .r_waddr_o (r_waddr), .hd_we_o (hd_we),
    .hd_waddr_o (hd_waddr), .wsh_o (wsh),
    .et_w_valid_o (et_w_valid), .et_layer_o (et_layer), .et_first_o (et_first), .et_noth_o (et_noth),
    .et_ol_o (et_ol), .et_osh_o (et_osh), .et_iter_end_o (et_iter_end), .et_cw_clr_o (et_cw_clr),
    .et_unit_it_o (et_unit_it), .et_dec_i (et_dec), .et_stop_i (et_stop),
    .et_set_o (et_set), .et_w_it_o (et_w_it), .et_par_first_o (et_par_first), .et_mode_o (et_mode_o),
    .cw_iters_o (cw_iters),
    .un_a_i (un_a), .un_sh_o (un_sh),
    .cw_start_o (cw_start), .cw_done_o (cw_done), .cw_half_o (cw_half), .busy_o (busy), .in_wait_o (in_wait),
    .hd_wait_o (hd_wait)
  );

  // ---------------------------------------------------------------------------------------------
  // code tables recomputed from SHIFT (independent of the ROM): split read order, write order, shifts
  // ---------------------------------------------------------------------------------------------
  int dc[MB], base[MB], rdo[MB][$], wro[MB][$], first_l[NB], last_l[NB];
  function automatic bit has(int r, int c); return SHIFT[r][c] >= 0; endfunction
  function automatic int prev_l(int r, int c);
    int p = r;
    do p = (p + MB - 1) % MB; while (!has(p, c));
    return p;
  endfunction
  task automatic build_tables();
    int b = 0;
    for (int c = 0; c < NB; c++) begin
      first_l[c] = -1;
      for (int r = 0; r < MB; r++) if (has(r, c)) begin if (first_l[c] < 0) first_l[c] = r; last_l[c] = r; end
    end
    for (int r = 0; r < MB; r++) begin
      int p = (r + MB - 1) % MB;
      rdo[r].delete();
      for (int c = 0; c < NB; c++) if (has(r, c) && !has(p, c)) rdo[r].push_back(c);
      for (int c = 0; c < NB; c++) if (has(r, c) && has(p, c)) rdo[r].push_back(c);
      dc[r] = rdo[r].size();
      base[r] = b;
      b += dc[r];
    end
    for (int r = 0; r < MB; r++) begin
      int n = (r + 1) % MB;
      wro[r].delete();
      for (int i = 0; i < rdo[n].size(); i++) if (has(r, rdo[n][i])) wro[r].push_back(rdo[n][i]);
      for (int c = 0; c < NB; c++) if (has(r, c) && !has(n, c)) wro[r].push_back(c);
    end
  endtask
  function automatic int rslot(int r, int c);
    for (int i = 0; i < rdo[r].size(); i++) if (rdo[r][i] == c) return i;
    return -1;
  endfunction
  function automatic int word_of(int r, int c, int g); return (D > 1) ? (g + SHIFT[r][c]) % D : 0; endfunction
  function automatic int rd_shift(int r, int c, int g, bit from_llr);
    if (D > 1) return ((g + SHIFT[r][c]) / D) % P;
    return from_llr ? SHIFT[r][c] : (SHIFT[r][c] - SHIFT[prev_l(r, c)][c] + Z) % Z;
  endfunction

  // tags
  function automatic longint utag(int cw, int it, int r, int g); return (((longint'(cw) * 64 + it) * 16 + r) * 8 + g); endfunction
  function automatic longint etag(int cw, int it, int r, int g, int j); return utag(cw, it, r, g) * 64 + j; endfunction
  function automatic longint vtag(int cw, int it, int r); return (longint'(cw) * 64 + it) * 16 + r; endfunction

  // ---------------------------------------------------------------------------------------------
  // environment state
  // ---------------------------------------------------------------------------------------------
  int  mode = 0;                 // 0 event, 1 random
  int  prof = 0, ncw = 0, cyc = 0, seed;
  bit  closed = 0;
  // per codeword plan / configuration
  int  plan_n[$], plan_e[$];       // event plan: iterations and stop kind (1 = ET stop)
  int  cfg_itmax[$], cfg_et[$], stop_at[$];  // applied configuration (recorded at the first read)
  int  cfg_mode[$];
  // iteration tag model: tag at the read pointer, toggle request of this cycle, tag of (cw, it)
  bit  rp_tag, rp_tog;
  bit  it_tag[longint];
  int  dec_itq[$], done_it[$];
  int  nx_itmax, nx_et, nx_stop;   // configuration on the inputs for the next codeword
  int  started = 0, done = 0;
  // LLR halves: 0 empty, 1 loading, 2 ready
  int  lh_st[2], lh_cw[2], ld_next_h, ld_next_cw, ld_due;
  int  rel_cnt;
  // hard halves: 0 core, 1 output; release schedule
  int  hh_st[2], hd_due_q[$];
  // ET decisions: scheduled cycles and outcomes, in order
  int  dec_t[$], dec_s[$], dec_fin[$], dec_ab[$], dec_cwq[$];
  int  last_dec_t;
  int  done_due[$], done_half[$];
  // write-side tracker of the ET model: codeword and iteration of the next iteration end
  int  ew_cw, ew_it;
  int  rel_hd_h = 0, ew_it_aborted = 0;
  int  q_wr_t[QD];
  int  lh_rdy_t[2], hh_free_t[2];

  // read program-order pointer
  int  rp_cw, rp_it, rp_r, rp_g, rp_j, nreads, rd_last_it1_t;
  bit  rp_new;
  // write program-order pointer
  int  wp_cw, wp_it, wp_r, wp_g, wp_i, wp_cnt_it[$];
  // version model
  longint ver_app[], ver_r[];
  // Q ring: occupant tag, state 0 free / 1 live / 2 dead, last Q read cycle
  longint q_tag[QD];
  int     q_st[QD], q_rd_t[QD];
  longint slot_of_tag[longint];     // read tag -> Q slot
  // history rings
  typedef struct { bit v; int cw, it, r, g, j, slot, sh, src; bit last, first, mask, dead, tag; } rh_t;
  rh_t    rh[HM];
  typedef struct { bit v; int slot; longint tag; int st; } qh_t;
  qh_t    qh[HM];
  typedef struct { bit v; int rpos; longint p2; } vh_t;
  vh_t    vh[HM];
  longint f_vis, p2_vis, f_due_tag;
  int     f_due_t;
  longint p2_next;
  bit     p2_load_pend;
  // statistics
  int     n_inwait, n_hdwait, n_extra_front, n_cancel_like, n_drop, n_late;
  int     it_start[longint];        // (cw, it) -> first read cycle
  int     cw_start_t[$], cw_dec_t[$];
  int     last_progress;

  // event lists
  typedef struct { int cw, it, r, g, c, w, q, src, sh, j; } evr_t;
  typedef struct { int cw, it, r, g, c, w, rp, q; } evw_t;
  evr_t   evr[int];
  evw_t   evw[int];
  int     ev_cstart[$], ev_clw[$], ev_n_r, ev_n_w, ev_m_r, ev_m_w, t0;
  int     ev_D, ev_L, ev_ET, ev_LAT, ev_QD;

  // ---------------------------------------------------------------------------------------------
  // event file
  // ---------------------------------------------------------------------------------------------
  task automatic read_events(string path);
    int fd = $fopen(path, "r");
    string line;
    int cnt[longint];
    if (fd == 0) $fatal(1, "TB_FILE cannot open event list %s", path);
    ev_n_r = 0; ev_n_w = 0;
    while ($fgets(line, fd)) begin
      int t, cw, it, r, g, c, w, x, y, z, h, pc;
      string s1;
      if (line.len() > 12 && line.substr(0, 9) == "# scenario") begin
        int i0 = 0;
        // "... D <d> (P <p>, storage <s>) L <l> (A <a>, B <b>) ET <e> ET_LAT <x> QD <q>"
        for (int i = 0; i + 3 < line.len(); i++) if (line.substr(i, i + 2) == " D ") begin i0 = i; break; end
        if ($sscanf(line.substr(i0, line.len() - 1), " D %d (P %d, storage %s L %d (A %d, B %d) ET %d ET_LAT %d QD %d",
                    ev_D, x, s1, ev_L, y, z, ev_ET, ev_LAT, ev_QD) != 9)
          $fatal(1, "TB_FILE cannot parse scenario line: %s", line);
      end else if (line.len() > 13 && line.substr(0, 12) == "# codewords (") begin
        string tok = "";
        int i0 = 0;
        for (int i = 0; i < line.len(); i++) if (line[i] == ":") begin i0 = i + 1; break; end
        for (int i = i0; i <= line.len(); i++) begin
          byte ch = (i < line.len()) ? line[i] : " ";
          if (ch == " " || ch == "\n") begin
            if (tok.len() > 0) begin
              plan_n.push_back(tok.substr(0, tok.len() - 2).atoi());
              plan_e.push_back(tok[tok.len() - 1] == "e");
            end
            tok = "";
          end else tok = {tok, string'(ch)};
        end
      end else if (line.substr(0, 4) == "CHECK") begin
        if ($sscanf(line, "CHECK hazard %d port %d", h, pc) != 2 || h != 0 || pc != 0)
          c_evc.fail($sformatf("reference model reports '%s'", line));
        else c_evc.pass();
      end else if (line[0] == "C") begin
        if ($sscanf(line, "C %d %d %d %d %d", cw, t, x, y, z) == 5) begin
          ev_cstart.push_back(t);
          ev_clw.push_back(y);
        end
      end else if (line[0] == "R") begin
        evr_t e;
        if ($sscanf(line, "R %d %d %d %d %d %d %d %d %d %d", t, e.cw, e.it, e.r, e.g, e.c, e.w, e.q, e.src, e.sh) != 10)
          $fatal(1, "TB_FILE bad R line: %s", line);
        if (!cnt.exists(utag(e.cw, e.it, e.r, e.g))) cnt[utag(e.cw, e.it, e.r, e.g)] = 0;
        e.j = cnt[utag(e.cw, e.it, e.r, e.g)];
        cnt[utag(e.cw, e.it, e.r, e.g)]++;
        if (evr.exists(t)) $fatal(1, "TB_FILE two reads at t %0d", t);
        evr[t] = e;
        ev_n_r++;
      end else if (line[0] == "W") begin
        evw_t e;
        if ($sscanf(line, "W %d %d %d %d %d %d %d %d %d", t, e.cw, e.it, e.r, e.g, e.c, e.w, e.rp, e.q) != 9)
          $fatal(1, "TB_FILE bad W line: %s", line);
        if (evw.exists(t)) $fatal(1, "TB_FILE two writes at t %0d", t);
        evw[t] = e;
        ev_n_w++;
      end
    end
    $fclose(fd);
    if (ev_D != D || ev_L != L || ev_LAT != ET_LAT || ev_QD != QD)
      $fatal(1, "TB_CFG event list D %0d L %0d ET_LAT %0d QD %0d, TB D %0d L %0d ET_LAT %0d QD %0d", ev_D, ev_L, ev_LAT,
             ev_QD, D, L, ET_LAT, QD);
    if (plan_n.size() != ev_cstart.size()) $fatal(1, "TB_FILE codeword list and C lines differ");
    $display("event list %s: %0d reads, %0d writes, %0d codewords, ET %0d", path, ev_n_r, ev_n_w, plan_n.size(), ev_ET);
  endtask

  // ---------------------------------------------------------------------------------------------
  // environment reset (start of a run, also after the mid-run reset)
  // ---------------------------------------------------------------------------------------------
  task automatic env_init();
    started = 0; done = 0;
    cfg_itmax.delete(); cfg_et.delete(); stop_at.delete(); cfg_mode.delete();
    rp_tag = 0; rp_tog = 0; it_tag.delete(); dec_itq.delete(); done_it.delete();
    for (int h = 0; h < 2; h++) begin lh_st[h] = 0; hh_st[h] = 0; lh_rdy_t[h] = 0; hh_free_t[h] = 0; end
    ld_next_h = 0; ld_next_cw = 0; ld_due = -1; rel_cnt = 0;
    hd_due_q.delete();
    dec_t.delete(); dec_s.delete(); dec_fin.delete(); dec_ab.delete(); dec_cwq.delete(); last_dec_t = 0;
    done_due.delete(); done_half.delete();
    ew_cw = 0; ew_it = 1;
    rp_cw = 0; rp_it = 1; rp_r = 0; rp_g = 0; rp_j = 0; rp_new = 1; nreads = 0; rd_last_it1_t = -1;
    wp_cw = 0; wp_it = 1; wp_r = 0; wp_g = 0; wp_i = 0; wp_cnt_it.delete();
    ver_app = new[NB * D]; ver_r = new[E * D];
    foreach (ver_app[i]) ver_app[i] = -1;
    foreach (ver_r[i]) ver_r[i] = -1;
    for (int s = 0; s < QD; s++) begin q_st[s] = 0; q_tag[s] = -1; q_rd_t[s] = -1000; q_wr_t[s] = -1; end
    slot_of_tag.delete();
    for (int i = 0; i < HM; i++) begin rh[i].v = 0; qh[i].v = 0; vh[i].v = 0; end
    f_vis = -1; p2_vis = -1; f_due_t = -1; p2_load_pend = 0;
    it_start.delete(); cw_start_t.delete(); cw_dec_t.delete();
    t0 = -1; ev_m_r = 0; ev_m_w = 0;
    last_progress = 0;
    next_cfg();
  endtask

  // configuration of the next codeword (index = started)
  task automatic next_cfg();
    int k = started;
    if (mode == 0) begin
      if (k < plan_n.size()) begin
        nx_et    = ev_ET;
        nx_itmax = plan_e[k] ? 63 : plan_n[k];
        nx_stop  = (plan_e[k] && ev_ET != 0) ? plan_n[k] : 99;
      end
    end else begin
      int im = 0, em = -1, s1 = 0;
      void'($value$plusargs("ITMAX=%d", im));
      void'($value$plusargs("ETM=%d", em));
      void'($value$plusargs("STOP1=%d", s1));
      if (im > 0) nx_itmax = im;
      else begin
        int u = $urandom_range(99);
        nx_itmax = (u < 60) ? $urandom_range(1, 5) : (u < 90) ? $urandom_range(6, 12) : $urandom_range(13, 63);
      end
      nx_et   = (em >= 0) ? em : $urandom_range(2);
      nx_stop = s1 ? 1 : $urandom_range(1, nx_itmax + 1);
    end
  endtask

  // ---------------------------------------------------------------------------------------------
  // stall delays
  // ---------------------------------------------------------------------------------------------
  function automatic int d_llr();
    int u = $urandom_range(99);
    if (mode == 0 || prof == 0) return 0;
    if (prof == 1) return (u < 50) ? 0 : (u < 90) ? $urandom_range(1, 60) : $urandom_range(61, 600);
    return (u < 30) ? 0 : (u < 70) ? $urandom_range(1, 200) : $urandom_range(201, 3000);
  endfunction
  function automatic int d_out();
    int u = $urandom_range(99);
    if (mode == 0 || prof == 0) return 0;
    if (prof == 1) return (u < 50) ? 0 : (u < 90) ? $urandom_range(1, 100) : $urandom_range(101, 800);
    return (u < 20) ? 0 : (u < 60) ? $urandom_range(1, 300) : $urandom_range(301, 4000);
  endfunction
  function automatic int d_et();
    int u = $urandom_range(99);
    if (mode == 0 || prof == 0) return 0;
    if (prof == 1) return (u < 70) ? 0 : (u < 95) ? $urandom_range(1, 4) : $urandom_range(5, 20);
    return (u < 40) ? 0 : (u < 80) ? $urandom_range(1, 6) : $urandom_range(7, 60);
  endfunction

  // ---------------------------------------------------------------------------------------------
  // input drivers (posedge, non-blocking): cycle cyc starts here
  // ---------------------------------------------------------------------------------------------
  int run_off_until = 0;
  task automatic drive();
    iter_max <= ITER_W'(nx_itmax);
    et_mode  <= 2'(nx_et);
    // LLR loader: load halves in order while codewords remain
    llr_rdy <= 1'b0;
    if (ld_due == cyc) begin
      lh_st[ld_next_h] = 2;
      lh_cw[ld_next_h] = ld_next_cw;
      lh_rdy_t[ld_next_h] = cyc;
      ld_next_cw++;
      ld_next_h ^= 1;
      ld_due = -1;
      llr_rdy <= 1'b1;
    end else if (ld_due < 0 && ld_next_cw < ncw && lh_st[ld_next_h] == 0) begin
      lh_st[ld_next_h] = 1;
      ld_due = cyc + 1 + d_llr();
    end
    // output release
    hd_free <= 1'b0;
    if (hd_due_q.size() > 0 && hd_due_q[0] <= cyc) begin
      void'(hd_due_q.pop_front());
      hh_st[rel_hd_h] = 0;
      hh_free_t[rel_hd_h] = cyc;
      rel_hd_h ^= 1;
      hd_free <= 1'b1;
    end
    // ET decision
    et_dec <= 1'b0;
    et_stop <= 1'b0;
    if (dec_t.size() > 0 && dec_t[0] == cyc) begin
      et_dec <= 1'b1;
      et_stop <= 1'(dec_s[0]);
    end
    // run_i drops (random mode, heavy profile)
    if (mode == 1 && prof == 2 && cyc >= run_off_until && $urandom_range(999) == 0) run_off_until = cyc + $urandom_range(1, 400);
    run <= (cyc >= run_off_until);
  endtask

  // ---------------------------------------------------------------------------------------------
  // monitor and checks (negedge of cycle cyc)
  // ---------------------------------------------------------------------------------------------
  function automatic int hm(int c); return ((c % HM) + HM) % HM; endfunction

  task automatic monitor();
    bit rd = llr_re || app_re;
    int c = cyc;
    bit dec_now = et_dec, abort_now = 0, fin_now = 0;
    int dec_cw_now = -1;
    // ---- busy: codewords started and not done up to the previous cycle
    if (busy !== (started > done)) c_cred.fail($sformatf("cycle %0d: busy %0d, started %0d done %0d", c, busy, started, done));
    else c_cred.pass();
    // ---- F visible this cycle (CNU last edge 2 cycles ago)
    if (f_due_t == c) f_vis = f_due_tag;
    if (p2_load_pend) begin p2_vis = p2_next; p2_load_pend = 0; end

    // ---- port
    if (llr_re && app_re) c_port.fail($sformatf("cycle %0d: LLR and APP read together", c)); else c_port.pass();
    if (rd) last_progress = c;

    // ---- read
    rh[hm(c)].v = 0;
    if (rd) begin
      int cw = rp_cw, it = rp_it, r = rp_r, g = rp_g, j = rp_j, col, w, sh_e, ai, rai;
      bit fl;
      longint tg;
      if (rp_new) begin
        // first read of a codeword: record the applied configuration
        if (!cw_start) c_ord.fail($sformatf("cycle %0d: first read of codeword %0d without cw_start_o", c, cw)); else c_ord.pass();
        if (!run) c_cred.fail($sformatf("cycle %0d: codeword started with run_i = 0", c)); else c_cred.pass();
        cfg_itmax.push_back((nx_itmax == 0) ? 1 : nx_itmax);
        cfg_et.push_back(nx_et != 0);
        cfg_mode.push_back(nx_et);
        stop_at.push_back(nx_stop);
        cw_start_t.push_back(c);
        if (t0 < 0) t0 = c;
        started++;
        rp_new = 0;
      end else if (cw_start) c_ord.fail($sformatf("cycle %0d: cw_start_o inside a codeword", c));
      if (!it_start.exists(longint'(cw) * 64 + it)) it_start[longint'(cw) * 64 + it] = c;
      if (r == 0 && g == 0 && j == 0) it_tag[longint'(cw) * 64 + it] = rp_tag;
      col = rdo[r][j];
      fl  = (it == 1) && (first_l[col] == r);
      w   = word_of(r, col, g);
      sh_e = rd_shift(r, col, g, fl);
      ai  = col * D + w;
      rai = (base[r] + j) * D + g;
      // order and address
      if (llr_re !== fl || (fl ? (llr_raddr !== LLR_AW'((cw % 2) * NB * D + ai)) : (app_raddr !== APP_AW'(ai))) ||
          !r_re || r_raddr !== R_AW'(rai))
        c_ord.fail($sformatf("cycle %0d: read cw %0d it %0d layer %0d g %0d slot %0d col %0d: got llr %0d app %0d addr %0d/%0d r %0d/%0d, exp src %0d addr %0d r %0d",
                   c, cw, it, r, g, j, col, llr_re, app_re, llr_raddr, app_raddr, r_re, r_raddr, fl, ai, rai));
      else c_ord.pass();
      // versions
      if (fl) begin
        int h = cw % 2;
        if (lh_st[h] != 2 || lh_cw[h] != cw) c_hz.fail($sformatf("cycle %0d: LLR read of cw %0d, half %0d state %0d holds cw %0d", c, cw, h, lh_st[h], lh_cw[h]));
        else c_hz.pass();
      end else begin
        longint exp = (r != first_l[col]) ? vtag(cw, it, prev_l(r, col)) : vtag(cw, it - 1, last_l[col]);
        if (ver_app[ai] != exp) c_hz.fail($sformatf("cycle %0d: APP word %0d (col %0d) read by cw %0d it %0d layer %0d sees version %0d, needs %0d",
                                          c, ai, col, cw, it, r, ver_app[ai], exp));
        else c_hz.pass();
      end
      if (it > 1) begin
        if (ver_r[rai] != vtag(cw, it - 1, r)) c_hz.fail($sformatf("cycle %0d: R entry %0d read by cw %0d it %0d layer %0d sees %0d", c, rai, cw, it, r, ver_r[rai]));
        else c_hz.pass();
      end
      // Q slot of this read
      tg = etag(cw, it, r, g, j);
      slot_of_tag[tg] = nreads % QD;
      rh[hm(c)] = '{1, cw, it, r, g, j, nreads % QD, sh_e, fl, (j == dc[r] - 1), (j == 0), (it == 1), 0, rp_tag};
      nreads++;
      // event list
      if (mode == 0) ev_read(c, cw, it, r, g, j, col, w, fl);
      // advance the program-order pointer
      if (j < dc[r] - 1) rp_j++;
      else begin
        rp_j = 0;
        if (g < D - 1) rp_g++;
        else begin
          rp_g = 0;
          if (r < MB - 1) rp_r++;
          else begin
            rp_r = 0;
            rp_tog = 1;
            if (it == 1) rd_last_it1_t = c;
            if (it < cfg_itmax[cw]) rp_it++;
            else begin rp_it = 1; rp_cw++; rp_new = 1; end
          end
        end
      end
    end else if (cw_start) c_ord.fail($sformatf("cycle %0d: cw_start_o without a read", c));

    // ---- phase 2: Q read, P2 load, VNU
    qh[hm(c)].v = 0;
    vh[hm(c)].v = 0;
    if (q_re) begin
      int s = q_raddr;
      qh[hm(c)] = '{1, s, q_tag[s], q_st[s]};
      q_rd_t[s] = c;
    end
    // ---- pipeline after the read: t+1, t+A-1, t+A, t+A+1
    begin
      rh_t h1 = rh[hm(c - 1)], hc = rh[hm(c - A + 1)], hq = rh[hm(c - A)], hu = rh[hm(c - A - 1)];
      if (h1.v) begin
        if (src !== h1.src || sh !== PW'(h1.sh)) c_pipe.fail($sformatf("cycle %0d: src/sh %0d/%0d exp %0d/%0d", c, src, sh, h1.src, h1.sh));
        else c_pipe.pass();
      end
      if (cnu_valid !== hc.v || (hc.v && (cnu_first !== hc.first || cnu_last !== hc.last || mask !== hc.mask || slot !== IDX_W'(hc.j))))
        c_pipe.fail($sformatf("cycle %0d: cnu v/first/last/mask/slot %0d %0d %0d %0d %0d exp %0d %0d %0d %0d %0d", c, cnu_valid,
                    cnu_first, cnu_last, mask, slot, hc.v, hc.first, hc.last, hc.mask, hc.j));
      else c_pipe.pass();
      if (cnu_valid && cnu_last) begin f_due_t = c + 2; f_due_tag = utag(hc.cw, hc.it, hc.r, hc.g); end
      if (q_we !== hq.v || (hq.v && q_waddr !== QAW'(hq.slot)))
        c_pipe.fail($sformatf("cycle %0d: q_we %0d slot %0d exp %0d slot %0d", c, q_we, q_waddr, hq.v, hq.slot));
      else c_pipe.pass();
      if (hu.v && hu.last) begin
        if (et_unit_it !== hu.tag || et_par_first !== (hu.r == 0 && hu.g == 0))
          c_pipe.fail($sformatf("cycle %0d: et_unit_it %0d par_first %0d exp %0d %0d (cw %0d it %0d layer %0d g %0d)", c,
                      et_unit_it, et_par_first, hu.tag, (hu.r == 0 && hu.g == 0), hu.cw, hu.it, hu.r, hu.g));
        else c_pipe.pass();
      end
      // Q ring write (occupant check)
      if (q_we) begin
        int s = q_waddr;
        if (q_st[s] == 1 && !(q_rd_t[s] <= c && q_rd_t[s] >= 0 && q_rd_t[s] > q_wr_t[s]))
          c_q.fail($sformatf("cycle %0d: Q slot %0d overwritten before its phase-2 read (occupant %0d)", c, s, q_tag[s]));
        else c_q.pass();
        q_tag[s] = etag(hq.cw, hq.it, hq.r, hq.g, hq.j);
        q_st[s]  = hq.dead ? 2 : 1;
        q_wr_t[s] = c;
      end
    end

    if (vnu_load) begin p2_next = f_vis; p2_load_pend = 1; end
    if (vnu_valid) vh[hm(c)] = '{1, rpos, p2_vis};
    if (q_re && !(evw_exists_rel(c + B))) n_extra_front += (mode == 0);

    if (qh[hm(c - B)].v && !app_we) n_drop++;
    // ---- write
    if (app_we || r_we || hd_we || et_w_valid) begin
      if (!(app_we && r_we && hd_we && et_w_valid)) c_ord.fail($sformatf("cycle %0d: write enables differ", c));
      check_write(c);
      last_progress = c;
    end

    // ---- ET decision this cycle (driven by the TB)
    if (dec_now) begin
      if (dec_t.size() == 0 || dec_t[0] != c) c_prog.fail($sformatf("cycle %0d: unexpected decision", c));
      else begin
        fin_now   = dec_fin[0];
        abort_now = dec_ab[0];
        dec_cw_now = dec_cwq[0];
        if (et_mode_o !== 2'(cfg_mode[dec_cw_now]))
          c_pipe.fail($sformatf("cycle %0d: decision of cw %0d with et_mode_o %0d, codeword mode %0d", c, dec_cw_now, et_mode_o, cfg_mode[dec_cw_now]));
        else c_pipe.pass();
        if (fin_now) done_it.push_back(dec_itq[0]);
        void'(dec_t.pop_front()); void'(dec_s.pop_front()); void'(dec_fin.pop_front()); void'(dec_ab.pop_front());
        void'(dec_cwq.pop_front()); void'(dec_itq.pop_front());
        if (fin_now) begin
          done_due.push_back(c + 1);
          done_half.push_back(dec_cw_now % 2);
          cw_dec_t.push_back(c);
        end
      end
    end
    if (abort_now) begin
      // speculative reads of the stopped codeword are dropped; the next read starts the next codeword
      if (rp_new || rp_cw != dec_cw_now || rp_it != ew_it_aborted + 1)
        c_ord.fail($sformatf("cycle %0d: stop of cw %0d iteration %0d while the reads are at cw %0d it %0d (new %0d)", c,
                   dec_cw_now, ew_it_aborted, rp_cw, rp_it, rp_new));
      else c_ord.pass();
      rp_cw = dec_cw_now + 1; rp_it = 1; rp_r = 0; rp_g = 0; rp_j = 0; rp_new = 1;
      rp_tog = 1;
      for (int s = 0; s < QD; s++) if (q_st[s] == 1) begin
        if ((q_tag[s] >> 6) / 8 / 16 % 64 <= ew_it_aborted && ((q_tag[s] >> 6) / 8 / 16 / 64) == dec_cw_now)
          c_q.fail($sformatf("cycle %0d: abort while Q slot %0d holds an unconsumed entry %0d of a kept iteration", c, s, q_tag[s]));
        q_st[s] = 2;
      end
      for (int k = 0; k <= A; k++) if (rh[hm(c - k)].v) rh[hm(c - k)].dead = 1;
    end

    // ---- codeword done
    if (done_due.size() > 0 && done_due[0] == c) begin
      int h = done_half.pop_front(), ni = done_it.pop_front();
      void'(done_due.pop_front());
      if (!cw_done || cw_half !== 1'(h) || cw_iters !== ITER_W'(ni))
        c_cred.fail($sformatf("cycle %0d: cw_done %0d half %0d iters %0d, expected done of half %0d after %0d iterations", c, cw_done, cw_half, cw_iters, h, ni));
      else c_cred.pass();
      if (hh_st[h] != 0) c_cred.fail($sformatf("cycle %0d: hard half %0d handed out twice", c, h));
      hh_st[h] = 1;
      hd_due_q.push_back(c + 1 + d_out());
      done++;
      last_progress = c;
    end else if (cw_done) c_cred.fail($sformatf("cycle %0d: unexpected cw_done", c));

    // ---- LLR release (cycle after the last iteration-1 read)
    if (llr_rel) begin
      int h = rel_cnt % 2;
      if (rd_last_it1_t != c - 1 || lh_st[h] != 2 || lh_cw[h] != rel_cnt)
        c_cred.fail($sformatf("cycle %0d: llr_rel of half %0d (state %0d cw %0d), release #%0d, last it-1 read at %0d", c, h, lh_st[h], lh_cw[h], rel_cnt, rd_last_it1_t));
      else c_cred.pass();
      lh_st[h] = 0;
      rel_cnt++;
    end else if (rd_last_it1_t == c - 1) c_cred.fail($sformatf("cycle %0d: no llr_rel after the last iteration-1 read", c));

    // ---- status outputs
    if (in_wait) begin
      n_inwait++;
      if (lh_st[started % 2] == 2 && lh_cw[started % 2] == started && lh_rdy_t[started % 2] < c)
        c_cred.fail($sformatf("cycle %0d: in_wait with a loaded half", c));
    end
    if (hd_wait) begin
      n_hdwait++;
      if (hh_st[0] == 0 && hh_st[1] == 0 && hh_free_t[0] < c && hh_free_t[1] < c)
        c_cred.fail($sformatf("cycle %0d: hd_wait with both hard halves owned by the core", c));
    end

    // ---- configuration for the next codeword
    if (cw_start) next_cfg();
    // ---- iteration tag: one toggle per cycle (next iteration read pointer, or a 'stop')
    if (rp_tog) begin rp_tag ^= 1'b1; rp_tog = 0; end
  endtask

  function automatic bit evw_exists_rel(int c);
    return (mode == 0 && t0 >= 0) ? evw.exists(c - t0) : 1'b1;
  endfunction

  // ---- one write
  task automatic check_write(int c);
    int cw = wp_cw, it = wp_it, r = wp_r, g = wp_g, i = wp_i, col, w, rp, ai, rai, hai, n;
    longint tg, ut;
    bit itlast, cwfirst, etf, bad = 0;
    qh_t qx = qh[hm(c - B)];
    vh_t vx = vh[hm(c - 1)];
    if (cw >= started) begin c_ord.fail($sformatf("cycle %0d: write of a codeword not started", c)); return; end
    col = wro[r][i];
    rp  = rslot(r, col);
    w   = word_of(r, col, g);
    ai  = col * D + w;
    rai = (base[r] + rp) * D + g;
    hai = (cw % 2) * NB * D + ai;
    itlast  = (r == MB - 1) && (g == D - 1) && (i == dc[r] - 1);
    cwfirst = (it == 1) && (r == 0) && (g == 0) && (i == 0);
    etf     = (it == 1) && (first_l[col] == r);
    tg = etag(cw, it, r, g, rp);
    ut = utag(cw, it, r, g);
    // addresses and ET fields
    bad = (app_waddr !== APP_AW'(ai)) || (r_waddr !== R_AW'(rai)) || (hd_waddr !== LLR_AW'(hai)) ||
          (et_layer !== LW'(r)) || (et_first !== etf) || (et_iter_end !== itlast) || (et_cw_clr !== cwfirst) ||
          (D > 1 && wsh !== PW'(rd_shift(r, col, g, 0))) || (D > 1 && et_set !== $bits(et_set)'(g)) ||
          !it_tag.exists(longint'(cw) * 64 + it) || (et_w_it !== it_tag[longint'(cw) * 64 + it]);
    n = 0;
    for (int r2 = 0; r2 < MB; r2++) if (r2 != r && has(r2, col)) begin
      bad |= (et_ol[n*LW +: LW] !== LW'(r2)) || (et_osh[n*LZ +: LZ] !== LZ'((SHIFT[r2][col] - SHIFT[r][col] + Z) % Z));
      n++;
    end
    bad |= (et_noth !== NOW'(n));
    if (bad) c_ord.fail($sformatf("cycle %0d: write cw %0d it %0d layer %0d g %0d op %0d col %0d: got app %0d r %0d hd %0d layer %0d first %0d end %0d clr %0d noth %0d ol %h osh %h wsh %0d, exp app %0d r %0d hd %0d first %0d end %0d clr %0d noth %0d",
                   c, cw, it, r, g, i, col, app_waddr, r_waddr, hd_waddr, et_layer, et_first, et_iter_end, et_cw_clr, et_noth, et_ol, et_osh, wsh,
                   ai, rai, hai, etf, itlast, cwfirst, n));
    else c_ord.pass();
    // Q ring read at w-B: right slot, holding this edge's entry
    if (!slot_of_tag.exists(tg)) slot_of_tag[tg] = -1;
    if (!qx.v || qx.slot != slot_of_tag[tg] || qx.tag != tg || qx.st != 1)
      c_q.fail($sformatf("cycle %0d: write of %0d: Q read at w-B v %0d slot %0d (exp %0d) entry %0d state %0d", c, tg, qx.v, qx.slot,
                 slot_of_tag[tg], qx.tag, qx.st));
    else c_q.pass();
    if (q_tag[qx.slot] == tg && q_st[qx.slot] == 1) q_st[qx.slot] = 0;
    // VNU at w-1 with P2 of this unit
    if (!vx.v || vx.rpos != rp) c_pipe.fail($sformatf("cycle %0d: VNU at w-1 v %0d rpos %0d exp %0d", c, vx.v, vx.rpos, rp)); else c_pipe.pass();
    if (vx.p2 != ut) c_fp.fail($sformatf("cycle %0d: write of unit %0d sees P2 unit %0d", c, ut, vx.p2)); else c_fp.pass();
    // R5: the first write of an iteration after the first (ET on) and of every codeword after the first needs
    // every ET decision delivered in an earlier cycle (the decisions of this cycle are still in dec_t)
    if (i == 0 && r == 0 && g == 0 && ((it > 1 && cfg_et[cw]) || (it == 1 && cw > 0))) begin
      if (dec_t.size() != 0) c_hz.fail($sformatf("cycle %0d: first write of cw %0d it %0d before the ET decision (due %0d)", c, cw, it, dec_t[0]));
      else c_hz.pass();
    end
    // hard half owned by the core
    if (hh_st[cw % 2] != 0) c_cred.fail($sformatf("cycle %0d: write of cw %0d into hard half %0d held by the output", c, cw, cw % 2));
    else c_cred.pass();
    // event list
    if (mode == 0) ev_write(c, cw, it, r, g, col, w, rp, slot_of_tag[tg]);
    // versions
    ver_app[ai] = vtag(cw, it, r);
    ver_r[rai]  = vtag(cw, it, r);
    // advance; iteration end -> ET decision
    if (i < dc[r] - 1) wp_i++;
    else begin
      wp_i = 0;
      if (g < D - 1) wp_g++;
      else begin
        wp_g = 0;
        if (r < MB - 1) wp_r++;
        else begin
          bit fin, st, ab;
          int t;
          wp_r = 0;
          // decision of iteration it of codeword cw
          st  = (cfg_et[cw] != 0) ? (it == stop_at[cw]) : $urandom_range(1);
          fin = (it >= cfg_itmax[cw]) || (cfg_et[cw] && st);
          ab  = !(it >= cfg_itmax[cw]) && cfg_et[cw] && st;
          t = c + ET_LAT + d_et();
          if (t > c + ET_LAT) n_late++;
          if (t <= last_dec_t) t = last_dec_t + 1;
          last_dec_t = t;
          dec_t.push_back(t); dec_s.push_back(st); dec_fin.push_back(fin); dec_ab.push_back(ab); dec_cwq.push_back(cw);
          dec_itq.push_back(it);
          if (ab) ew_it_aborted = it;
          if (fin) begin
            int exp_n = cfg_et[cw] ? ((stop_at[cw] < cfg_itmax[cw]) ? stop_at[cw] : cfg_itmax[cw]) : cfg_itmax[cw];
            if (it != exp_n) c_prog.fail($sformatf("codeword %0d ends after %0d iterations, expected %0d", cw, it, exp_n));
            else c_prog.pass();
            wp_it = 1; wp_cw++;
          end else wp_it++;
        end
      end
    end
  endtask

  // ---- event-list comparison (t relative to the first read)
  task automatic ev_read(int c, int cw, int it, int r, int g, int j, int col, int w, bit fl);
    int t = c - t0;
    if (!evr.exists(t)) begin c_evr.fail($sformatf("t %0d: read cw %0d it %0d layer %0d col %0d not in the event list", t, cw, it, r, col)); return; end
    begin
      evr_t e = evr[t];
      if (e.cw != cw || e.it != it || e.r != r || e.g != g || e.c != col || e.w != w || e.src != fl || e.j != j ||
          e.sh != rd_shift(r, col, g, fl) || e.q != (nreads - 1) % QD)
        c_evr.fail($sformatf("t %0d: read cw %0d it %0d layer %0d g %0d col %0d word %0d src %0d slot %0d q %0d, event cw %0d it %0d layer %0d g %0d col %0d word %0d src %0d slot %0d q %0d sh %0d",
                   t, cw, it, r, g, col, w, fl, j, (nreads - 1) % QD, e.cw, e.it, e.r, e.g, e.c, e.w, e.src, e.j, e.q, e.sh));
      else begin c_evr.pass(); ev_m_r++; end
    end
  endtask
  task automatic ev_write(int c, int cw, int it, int r, int g, int col, int w, int rp, int q);
    int t = c - t0;
    if (!evw.exists(t)) begin c_evw.fail($sformatf("t %0d: write cw %0d it %0d layer %0d col %0d not in the event list", t, cw, it, r, col)); return; end
    begin
      evw_t e = evw[t];
      if (e.cw != cw || e.it != it || e.r != r || e.g != g || e.c != col || e.w != w || e.rp != rp || e.q != q)
        c_evw.fail($sformatf("t %0d: write cw %0d it %0d layer %0d col %0d rpos %0d q %0d, event cw %0d it %0d layer %0d col %0d rpos %0d q %0d",
                   t, cw, it, r, col, rp, q, e.cw, e.it, e.r, e.c, e.rp, e.q));
      else begin c_evw.pass(); ev_m_w++; end
    end
  endtask
  // per cycle: an expected event that the DUT did not produce
  task automatic ev_missing(int c);
    int t = c - t0;
    if (t0 < 0) return;
    if (evr.exists(t) && !(llr_re || app_re)) c_evr.fail($sformatf("t %0d: event-list read (cw %0d it %0d layer %0d col %0d) missing", t, evr[t].cw, evr[t].it, evr[t].r, evr[t].c));
    if (evw.exists(t) && !app_we) c_evw.fail($sformatf("t %0d: event-list write (cw %0d it %0d layer %0d col %0d) missing", t, evw[t].cw, evw[t].it, evw[t].r, evw[t].c));
  endtask

  // ---- closed forms (ip1_arch.md 6.5, 9.3), event mode with +CLOSED=1
  task automatic closed_forms();
    int n = plan_n.size();
    if (ET_LAT != 3 || L != 6) begin c_cyc.fail("closed forms need ET_LAT 3, L 6"); return; end
    if (n == 1 && plan_n[0] >= 3 && !plan_e[0]) begin
      int N = plan_n[0], got = it_start[longint'(0) * 64 + N] - it_start[longint'(0) * 64 + N - 1], exp;
      exp = (ev_ET != 0) ? ((D == 1) ? 276 : (D == 2) ? 549 : 1095) : ((D == 1) ? 273 : -1);
      if (QD != 64) exp = (ev_ET != 0 && D == 1 && QD == 48) ? 291 : (ev_ET != 0 && D == 1 && QD == 40) ? 355 : -1;
      $display("CLOSED steady: cycles per iteration %0d (iterations %0d -> %0d), closed form %0d", got, N - 1, N, exp);
      if (got != exp) c_cyc.fail($sformatf("steady iteration %0d, closed form %0d", got, exp)); else c_cyc.pass();
    end else begin
      bit same = 1;
      for (int k = 1; k < n; k++) same &= (plan_n[k] == plan_n[0]) && (plan_e[k] == plan_e[0]);
      if (!same || n < 3 || D != 1 || ev_ET == 0) begin c_cyc.fail("closed forms: need >= 3 identical codewords, P = Z, ET on"); return; end
      begin
        int N = plan_n[0], per = cw_start_t[n - 1] - cw_start_t[n - 2], lat = cw_dec_t[0] - cw_start_t[0] + 1;
        int eper = plan_e[0] ? 276 * N + 40 : 276 * N, elat = 276 * N + 40;
        $display("CLOSED %0d x %0d%s: period %0d (closed form %0d), latency start..decision %0d (closed form %0d)", n, N,
                 plan_e[0] ? "e" : "m", per, eper, lat, elat);
        if (per != eper) c_cyc.fail($sformatf("period %0d, closed form %0d", per, eper)); else c_cyc.pass();
        if (lat != elat) c_cyc.fail($sformatf("latency %0d, closed form %0d", lat, elat)); else c_cyc.pass();
      end
    end
  endtask

  // ---------------------------------------------------------------------------------------------
  // clocked processes
  // ---------------------------------------------------------------------------------------------
  bit active = 0, seeded_p = 0, seeded_n = 0;
  // the random delays and decisions are drawn in these two processes: seed them from +SEED as well
  always @(posedge clk) if (active) begin
    if (!seeded_p) begin process::self().srandom(seed * 2 + 1); seeded_p = 1; end
    cyc++; drive();
  end
  always @(negedge clk) if (active && rst_n) begin
    if (!seeded_n) begin process::self().srandom(seed * 2 + 2); seeded_n = 1; end
    monitor();
    if (mode == 0) ev_missing(cyc);
  end

  task automatic do_reset(int ncyc);
    active = 0;
    #2 rst_n = 1'b0;                     // asynchronous assert (not on an edge)
    run <= 1'b0; llr_rdy <= 1'b0; hd_free <= 1'b0; et_dec <= 1'b0; et_stop <= 1'b0;
    repeat (ncyc) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;         // synchronous-looking deassert away from the edge
    cyc = 0;
    rel_hd_h = 0; run_off_until = 0;
    env_init();
    active = 1;
  endtask

  task automatic run_until_done(int max_cycles, int idle_tail);
    while (done < ncw && cyc < max_cycles && cyc - last_progress < 20000) @(posedge clk);
    if (done < ncw) c_prog.fail($sformatf("only %0d of %0d codewords done after %0d cycles (last progress %0d)", done, ncw, cyc, last_progress));
    else c_prog.pass();
    repeat (idle_tail) @(posedge clk);
    if (dec_t.size() != 0) c_prog.fail($sformatf("%0d decisions still pending at the end", dec_t.size()));
  endtask

  initial begin
    automatic string ev = "";
    automatic int rstmid = 0, ncw_r = 200;
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("MODE=%d", mode));
    void'($value$plusargs("PROF=%d", prof));
    void'($value$plusargs("NCW=%d", ncw_r));
    void'($value$plusargs("EV=%s", ev));
    void'($value$plusargs("CLOSED=%d", closed));
    void'($value$plusargs("RSTMID=%d", rstmid));
    build_tables();
    $display("dec_ctrl TB: code %s Z %0d P %0d (D %0d) QD %0d SH_PIPE %0d (A %0d, L %0d) ET_LAT %0d, mode %0d prof %0d seed %0d",
             CODE_NAME, Z, P, D, QD, SH_PIPE, A, L, ET_LAT, mode, prof, seed);
    if (rstmid > 0) begin
      // random traffic, reset in the middle, then the event run
      mode = 1; prof = 1; ncw = 50;
      do_reset(3);
      repeat (rstmid) @(posedge clk);
      $display("reset asserted at cycle %0d (started %0d, done %0d codewords)", cyc, started, done);
      mode = 0; prof = 0;
      // the shadow state of the interrupted run is discarded with the reset (its checks so far stay counted)
    end
    if (mode == 0) begin
      if (ev == "") $fatal(1, "TB_CFG event mode needs +EV=<file>");
      read_events(ev);
      ncw = plan_n.size();
    end else ncw = ncw_r;
    do_reset($urandom_range(2, 6));
    run_until_done(mode == 0 ? 400000 : 20000000, 300);
    if (mode == 0) begin
      $display("event comparison: reads %0d of %0d matched, writes %0d of %0d matched, extra phase-2 fronts (dropped by a stop) %0d",
               ev_m_r, ev_n_r, ev_m_w, ev_n_w, n_extra_front);
      if (ev_m_r != ev_n_r || ev_m_w != ev_n_w) c_evc.fail("not every event matched"); else c_evc.pass();
      for (int k = 0; k < ncw; k++) begin
        if (cw_start_t[k] - t0 != ev_cstart[k]) c_evc.fail($sformatf("cw %0d start t %0d, event %0d", k, cw_start_t[k] - t0, ev_cstart[k]));
        else c_evc.pass();
        if (cw_dec_t[k] - t0 != ev_clw[k] + ET_LAT) c_evc.fail($sformatf("cw %0d decision t %0d, event last write %0d + ET_LAT", k, cw_dec_t[k] - t0, ev_clw[k]));
        else c_evc.pass();
      end
      if (closed) closed_forms();
    end
    $display("codewords %0d, reads %0d, cycles %0d, in_wait cycles %0d, hd_wait cycles %0d, late ET decisions %0d, phase-2 fronts without write (cancel or stop) %0d",
             done, nreads, cyc, n_inwait, n_hdwait, n_late, n_drop);
    begin
      automatic tb_checker l[$] = '{c_ord, c_hz, c_pipe, c_q, c_fp, c_port, c_cred, c_prog};
      if (mode == 0) begin l.push_back(c_evr); l.push_back(c_evw); l.push_back(c_evc); end
      if (mode == 0 && closed) l.push_back(c_cyc);
      void'(tb_final_report(l));
    end
    $finish;
  end
endmodule
