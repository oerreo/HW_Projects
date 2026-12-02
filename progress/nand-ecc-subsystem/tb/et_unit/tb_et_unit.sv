// tb_et_unit: et_unit (rtl/l1/et_unit.sv), N4-5.
// Stimulus = a stream of column writes (phase 2) and CNU unit results (par) of consecutive codewords:
//   MODE 1 (trace): golden frames (tb_frame_pkg, ROM order) decoded with gd_decode_trace; per iteration it,
//          layer L, check set g (D = Z / P, lane u = check g + D*u) one unit with par_bad = OR of g_tr_par over
//          the set (par_first for L = 0, g = 0), and the LAYER_DC[L] writes in ROM write order (entry e: column
//          WR_COL[e], read slot WR_RPOS[e]): h = LO < 0, ha = LI < 0 of (check, rpos), w_first = (it == 0 &&
//          FIRST_L[col] == L), noth/ol/osh = WR_NOTH/WR_OL/WR_OSH[e], iter_end on the last write.
//          Expected at the end of iteration it: S = gd_syndrome_vec(g_tr_iter(it) hard) bit by bit (DUT snapshot
//          and TB reference model), synd_zero = (S == 0), nunsat = popcount, etb_ok = st[0] && !st[1] and
//          hchg = st[3] of gd_tr_etb, stop by the mode; the golden stop iteration must agree.
//   MODE 2 (random δ): random write entries of the ROM (any layer, column, check set), random h / ha (dense,
//          sparse, no change, a single change in the iter_end write only), random w_first, iterations of random length, segments that replay the previous
//          segment (S returns to its earlier value, so S = 0 and synd_zero = 1 occur), random units and par.
//          Expected from the TB reference model only.
// TB reference model (independent of the ROM relative shifts): a written lane u of (layer r, column c, set g)
// is variable v = (g + D*u + SHIFT[r][c]) mod Z; its bit ds = w_first ? h : h ^ ha is XORed into check
// (r2, (v - SHIFT[r2][c]) mod Z) of every layer r2 with SHIFT[r2][c] >= 0. hchg += popcount(h ^ ha), chg per
// iteration, par banks by tag. The reference is compared with the golden syndrome in MODE 1.
// Schedule (per cycle, random): unit issue (+UPCT percent), write issue (gap +GPCT percent). Iteration tags
// toggle with every iteration generated (global, including discarded speculative iterations). Units of
// iteration k of a codeword only when the decision of k - 2 is done; writes of k after the decision of k - 1,
// or right after the iter_end write of k - 1 in "no wait" codewords (+NOWAIT percent). A codeword that stops
// early by ET gets a discarded speculative iteration (random par units, dropped at its last decision); a
// codeword that ends at the cap (R6) lets the next codeword's iteration-1 units start before its decision.
// cw_clr_i at the last decision cycle of the previous codeword or 1..2 cycles later, sometimes in the same
// cycle as the first write. mode_i changes after the previous codeword's last decision.
// Checks (negedge): dec_valid_o exactly ET_LAT after each iter_end write and never otherwise, with synd_zero_o,
// etb_ok_o, stop_o, hchg_o and the S snapshot (dut.snap_q, check (r, g + D*u) at bit (r*D + g)*P + u);
// nunsat_valid_o exactly NUNSAT_LAT = 3 + MB + 1 after the iter_end write, nunsat_o; localparams LATENCY =
// ET_LAT, NUNSAT_LAT = MB + 4.
// Plusargs: +SEED, +MODE (default 1), +KIND/+NCH/+NRF/+CHSEED (trace frames, as tb_cnu_array, default 15/4/4),
// +NRCW (random codewords, default 50), +UPCT (default 50), +GPCT (default 10), +NOWAIT (default 30),
// +CODE_DIR, +TLC.
`timescale 1ns / 1ps
module tb_et_unit #(
  parameter int P      = 128,
  parameter int ET_LAT = 3,
  parameter int W_CH   = 6,
  parameter int W_M    = 7,
  parameter int W_A    = 8,
  parameter bit AUPD   = 1'b1
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;
  import tb_frame_pkg::*;
  import ldpc_code_pkg::CODE_NAME, ldpc_code_pkg::MB, ldpc_code_pkg::NB, ldpc_code_pkg::Z, ldpc_code_pkg::E,
         ldpc_code_pkg::OTH, ldpc_code_pkg::LAYER_DC, ldpc_code_pkg::LAYER_BASE, ldpc_code_pkg::FIRST_L,
         ldpc_code_pkg::WR_COL, ldpc_code_pkg::WR_RPOS, ldpc_code_pkg::WR_NOTH, ldpc_code_pkg::WR_OL,
         ldpc_code_pkg::WR_OSH, ldpc_code_pkg::SHIFT;

  localparam int D     = Z / P;
  localparam int LZ    = $clog2(Z);
  localparam int LW    = (MB > 1) ? $clog2(MB) : 1;
  localparam int DW    = (D > 1) ? $clog2(D) : 1;
  localparam int NS    = MB * Z;
  localparam int CHMAX = 2 ** (W_CH - 1) - 1;
  localparam int SPEC_NUNSAT_LAT = 3 + MB + 1;
  localparam int HCHG_W = ldpc_pkg::HCHG_W, NUNSAT_W = ldpc_pkg::NUNSAT_W;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic                 cw_clr_i = 1'b0, w_valid_i = 1'b0, w_first_i = 1'b0, iter_end_i = 1'b0, w_it_i = 1'b0;
  logic [1:0]           mode_i = '0;
  logic [LW-1:0]        w_layer_i = '0;
  logic [DW-1:0]        w_set_i = '0;
  logic [P-1:0]         h_i = '0, ha_i = '0;
  logic [1:0]           noth_i = '0;
  logic [OTH*LW-1:0]    ol_i = '0;
  logic [OTH*LZ-1:0]    osh_i = '0;
  logic                 par_valid_i = 1'b0, par_bad_i = 1'b0, par_first_i = 1'b0, unit_it_i = 1'b0;
  logic                 dec_valid_o, stop_o, synd_zero_o, etb_ok_o, nunsat_valid_o;
  logic [HCHG_W-1:0]    hchg_o;
  logic [NUNSAT_W-1:0]  nunsat_o;

  et_unit #(.Z(Z), .MB(MB), .P(P), .OTH(OTH), .ET_LAT(ET_LAT)) dut (
    .clk, .rst_n, .cw_clr_i, .mode_i, .w_valid_i, .w_layer_i, .w_set_i, .w_first_i, .h_i, .ha_i, .noth_i,
    .ol_i, .osh_i, .iter_end_i, .w_it_i, .par_valid_i, .par_bad_i, .par_first_i, .unit_it_i,
    .dec_valid_o, .stop_o, .synd_zero_o, .etb_ok_o, .hchg_o, .nunsat_valid_o, .nunsat_o);

  tb_checker c_dv = new("dec_valid"), c_s = new("synd_bits"), c_sz = new("synd_zero"), c_etb = new("etb_ok"),
             c_stop = new("stop"), c_hchg = new("hchg"), c_nv = new("nunsat_valid"), c_ns = new("nunsat"),
             c_ref = new("ref_vs_golden"), c_gstop = new("golden_stop_iter"), c_lat = new("spec_lat");

  // ---- operations
  typedef struct { int cw; int it; bit bad; bit first; bit tag; bit spec; longint unsigned id; } uop_t;
  typedef struct { int cw; int it; int L; int g; int e; logic [P-1:0] h; logic [P-1:0] ha; bit first; bit iend;
                   bit tag; longint unsigned uid; } wop_t;
  typedef struct { int cw; int it; bit gold; bit [NS-1:0] s; bit etb; int hchg; bit stop_g; } gexp_t;
  typedef struct { longint unsigned cyc; int cw; int it; bit [NS-1:0] s; int cnt; bit sz; bit etb; int hchg;
                   bit stop; } dexp_t;
  uop_t  uq[$];
  wop_t  wq[$];
  gexp_t gq[$];          // golden expectation per iteration (MODE 1), in iteration order
  dexp_t dq[$], nq[$];   // decision / nunsat expectations by cycle
  bit    uiss [longint unsigned];
  longint unsigned uid_next = 0;
  bit    gtag = 1'b0;

  // per codeword
  int    cw_mode [int], cw_last [int], cw_r6 [int], cw_nowait [int];
  longint unsigned iend_cyc [int][int];     // [cw][it] cycle of the iter_end write
  int    n_cw_gen = 0;
  int    cur = 0;                            // codeword whose writes are issued
  bit    clr_done [int];
  longint unsigned clr_ok_cyc = 0, mode_ok_cyc = 0;

  // reference model
  bit [NS-1:0] sref;
  int hchg_ref = 0;
  bit chg_ref = 1'b0;
  bit [1:0] pb_ref = '0;

  longint unsigned cyc = 0;
  chandle g;
  int mode_tb = 1, upct = 50, gpct = 10, nowait_pct = 30;
  longint n_writes = 0, n_units = 0, n_dec = 0, n_sz = 0, n_etb = 0, n_stop = 0, n_spec = 0, n_r6 = 0,
          n_clr_same = 0, n_nowait = 0, n_first = 0, n_frames = 0;

  task automatic step();
    @(posedge clk);
    cyc++;
  endtask

  function automatic int popc(logic [P-1:0] x);
    int c = 0;
    for (int u = 0; u < P; u++) c += x[u];
    return c;
  endfunction

  function automatic int layer_of(int e);
    for (int L = MB - 1; L >= 0; L--) if (e >= LAYER_BASE[L]) return L;
    return 0;
  endfunction

  // reference S update of one write
  function automatic void ref_write(wop_t w);
    logic [P-1:0] ds = w.first ? w.h : (w.h ^ w.ha);
    int c = WR_COL[w.e];
    for (int u = 0; u < P; u++)
      if (ds[u]) begin
        int v = (w.g + D * u + SHIFT[w.L][c]) % Z;
        for (int r2 = 0; r2 < MB; r2++)
          if (SHIFT[r2][c] >= 0) sref[r2*Z + (v - SHIFT[r2][c] + Z) % Z] ^= 1'b1;
      end
  endfunction

  // ---------------------------------------------------------------- codeword generation
  function automatic bit new_tag();
    bit t = gtag;
    gtag = ~gtag;
    return t;
  endfunction

  function automatic void push_unit(int c, int it, bit bad, bit first, bit tag, bit spec);
    uop_t x = '{cw: c, it: it, bad: bad, first: first, tag: tag, spec: spec, id: uid_next};
    uq.push_back(x);
    uid_next++;
  endfunction

  // spec iteration of a codeword that stops early: random units (discarded)
  function automatic void push_spec(int c, int it);
    bit t = new_tag();
    int nu = $urandom_range(1, MB * D);
    for (int k = 0; k < nu; k++) push_unit(c, it, 1'($urandom_range(3) == 0), k == 0, t, 1'b1);
  endfunction

  // golden codeword from a frame
  task automatic gen_trace(byte llr[], int et, int cap, string tag);
    byte hard[];
    int iters, synd, ok, c = n_cw_gen;
    hard = new[llr.size()];
    ok = gd_decode_trace(g, llr, hard, iters, synd);
    if (ok < 0) $fatal(1, "gd_decode_trace failed (%s)", tag);
    n_frames++;
    cw_mode[c] = et; cw_last[c] = iters - 1; cw_r6[c] = iters == cap;
    cw_nowait[c] = $urandom_range(99) < nowait_pct;
    for (int it = 0; it < iters; it++) begin
      bit t = new_tag();
      byte hd[], sv[];
      shortint app[];
      int st[];
      gexp_t ge;
      for (int L = 0; L < MB; L++) begin
        int dc = LAYER_DC[L];
        shortint li[], lo[];
        byte par[];
        li = new[Z*dc]; lo = new[Z*dc]; par = new[Z];
        if (gd_tr_layer(g, it, L, G_LI, li) != Z*dc || gd_tr_layer(g, it, L, G_LO, lo) != Z*dc ||
            gd_tr_par(g, it, L, par) != Z)
          $fatal(1, "trace read failed: %s it %0d L %0d", tag, it, L);
        for (int gs = 0; gs < D; gs++) begin
          bit bad = 1'b0;
          longint unsigned uid = uid_next;
          for (int u = 0; u < P; u++) bad |= par[gs + D*u] != 0;
          push_unit(c, it, bad, L == 0 && gs == 0, t, 1'b0);
          for (int w = 0; w < dc; w++) begin
            wop_t x;
            int e = LAYER_BASE[L] + w, rp = WR_RPOS[e];
            x.cw = c; x.it = it; x.L = L; x.g = gs; x.e = e; x.tag = t; x.uid = uid;
            for (int u = 0; u < P; u++) begin
              int k = (gs + D*u) * dc + rp;
              x.h[u] = lo[k] < 0; x.ha[u] = li[k] < 0;
            end
            x.first = it == 0 && FIRST_L[WR_COL[e]] == L;
            x.iend  = L == MB - 1 && gs == D - 1 && w == dc - 1;
            wq.push_back(x);
          end
        end
      end
      hd = new[llr.size()]; app = new[llr.size()]; sv = new[NS]; st = new[4];
      if (gd_tr_iter(g, it, app, hd) <= 0 || gd_syndrome_vec(g, hd, sv) < 0 || gd_tr_etb(g, it, st) != 0)
        $fatal(1, "trace iteration read failed: %s it %0d", tag, it);
      ge.cw = c; ge.it = it; ge.gold = 1'b1;
      for (int i = 0; i < NS; i++) ge.s[i] = sv[i][0];
      ge.etb = st[0] != 0 && st[1] == 0;
      ge.hchg = st[3];
      ge.stop_g = (it == iters - 1) && (iters < cap || (et == DF_ET_A ? ok : (et == DF_ET_B ? ok : 0)));
      // golden consistency: an earlier iteration must not meet the stop condition
      if (et == DF_ET_A && it < iters - 1 && ge.s == '0) c_gstop.fail($sformatf("%s: S = 0 at it %0d < last", tag, it));
      else if (et == DF_ET_B && it < iters - 1 && ge.etb) c_gstop.fail($sformatf("%s: etb at it %0d < last", tag, it));
      else c_gstop.pass();
      gq.push_back(ge);
    end
    if (gd_hchg(g) != gq[$].hchg) c_gstop.fail($sformatf("%s: gd_hchg %0d != last st[3] %0d", tag, gd_hchg(g), gq[$].hchg));
    else c_gstop.pass();
    if (!cw_r6[c]) push_spec(c, iters);
    n_cw_gen++;
  endtask

  // random codeword (MODE 2)
  task automatic gen_random();
    int c = n_cw_gen, nit = $urandom_range(1, 6);
    wop_t prev[$], seg[$];
    cw_mode[c] = $urandom_range(2); cw_last[c] = nit - 1; cw_r6[c] = $urandom_range(1);
    cw_nowait[c] = $urandom_range(99) < nowait_pct;
    for (int it = 0; it < nit; it++) begin
      bit t = new_tag();
      bit clean = $urandom_range(99) < 40;
      int nu = $urandom_range(1, 2 * MB * D);
      int kind = $urandom_range(99);
      for (int k = 0; k < nu; k++) push_unit(c, it, clean ? 1'b0 : 1'($urandom_range(3) == 0), k == 0, t, 1'b0);
      seg.delete();
      if (kind < 25 && prev.size() > 0) begin
        seg = prev;                                       // replay: S returns to the value before prev
      end else begin
        int nw = $urandom_range(MB + 2, 4 * MB + 20), dens = $urandom_range(4);
        for (int k = 0; k < nw; k++) begin
          wop_t x;
          x.e = $urandom_range(E - 1); x.L = layer_of(x.e); x.g = $urandom_range(D - 1);
          for (int u = 0; u < P; u++) begin
            x.ha[u] = $urandom_range(1);
            case (dens)
              0, 4: x.h[u] = x.ha[u];                           // no change (4: except the last write)
              1: x.h[u] = x.ha[u] ^ ($urandom_range(P - 1) == 0); // sparse change
              default: x.h[u] = $urandom_range(1);
            endcase
          end
          x.first = $urandom_range(9) == 0;
          if (dens == 4) x.first = 1'b0;
          if (dens == 4 && k == nw - 1) x.h[$urandom_range(P - 1)] ^= 1'b1;   // the only change: iter_end write
          seg.push_back(x);
        end
      end
      prev = seg;
      foreach (seg[k]) begin
        wop_t x = seg[k];
        x.cw = c; x.it = it; x.tag = t; x.uid = uid_next - 1;     // after the last unit of the iteration
        x.iend = k == seg.size() - 1;
        wq.push_back(x);
      end
      begin
        gexp_t ge;
        ge.cw = c; ge.it = it; ge.gold = 1'b0;
        gq.push_back(ge);
      end
    end
    if (!cw_r6[c]) push_spec(c, nit);
    n_cw_gen++;
  endtask

  // ---------------------------------------------------------------- schedule
  int nframe_left;
  task automatic gen_next();
    if (nframe_left <= 0) return;
    nframe_left--;
    if (mode_tb == 1) gen_frame_next();
    else gen_random();
  endtask

  // trace frame list
  int fl_kind[$], fl_k[$];
  chandle ch[4];
  longint unsigned chseed = 64'h4E34;
  task automatic gen_frame_next();
    int kind = fl_kind.pop_front(), k = fl_k.pop_front(), it, et;
    byte l[];
    string tag;
    if (kind == FK_SAT || kind == FK_DEG2) begin
      tag = fr_dir(g, kind, k, CHMAX, l, it, et);
    end else begin
      int r = $urandom_range(99);
      if (kind == FK_CH) begin
        int n = gd_info(g, G_N);
        byte u[], cw[], q[];
        u = new[gd_info(g, G_K)]; cw = new[n]; q = new[n]; l = new[n];
        void'(gd_frame(g, ch[k % 4], chseed, longint'(k), 0, u, cw, q, l));
        tag = $sformatf("ch%0d", k);
      end else begin
        fr_rnd(g, CHMAX, $urandom_range(1) ? $urandom_range(10) : $urandom_range(100), l);
        tag = $sformatf("rnd%0d", k);
      end
      if (r < 50) begin et = DF_ET_A; it = 20; end
      else if (r < 85) begin et = DF_ET_B; it = 20; end
      else begin et = DF_ET_NONE; it = $urandom_range(1, 6); end
      if (et != DF_ET_NONE && $urandom_range(9) == 0) it = $urandom_range(2, 8);
    end
    fr_cfg(g, W_CH, W_M, W_A, 12, it, et, AUPD);
    gen_trace(l, et, it, tag);
  endtask

  function automatic longint unsigned dec_cyc(int c, int k);
    if (!iend_cyc.exists(c) || !iend_cyc[c].exists(k)) return 64'hFFFF_FFFF_FFFF_FFFF;
    return iend_cyc[c][k] + ET_LAT;
  endfunction

  // tag owner: the iteration whose units were issued last with that tag
  typedef struct { int cw; int it; bit spec; bit valid; } own_t;
  own_t owner [2];

  function automatic bit owner_done(own_t o);
    if (!o.valid) return 1'b1;
    return dec_cyc(o.cw, o.spec ? cw_last[o.cw] : o.it) <= cyc;
  endfunction

  // contract: two iterations in flight have different tags; codeword order; R6 prefetch of iteration 1
  function automatic bit unit_ok(uop_t x);
    own_t o = owner[x.tag];
    if (x.cw > cur && !(x.cw == cur + 1 && x.it == 0 && cw_r6[cur] && iend_cyc.exists(cur) &&
                        iend_cyc[cur].exists(cw_last[cur]))) return 1'b0;
    if (x.cw < cur && !x.spec) return 1'b0;
    if (o.valid && !(o.cw == x.cw && o.it == x.it) && !owner_done(o)) return 1'b0;
    return 1'b1;
  endfunction

  function automatic bit write_ok(wop_t x);
    if (x.cw != cur || !clr_done.exists(cur)) return 1'b0;
    if (!uiss.exists(x.uid)) return 1'b0;
    if (x.it > 0 && dec_cyc(x.cw, x.it - 1) > cyc) begin
      if (!cw_nowait[x.cw] || !iend_cyc.exists(x.cw) || !iend_cyc[x.cw].exists(x.it - 1)) return 1'b0;
    end
    return 1'b1;
  endfunction

  task automatic play();
    bit busy = 1'b1;
    gen_next();
    gen_next();
    while (busy) begin
      // defaults: random data on disabled inputs
      w_valid_i <= 1'b0; par_valid_i <= 1'b0; cw_clr_i <= 1'b0;
      begin
        logic [P-1:0] rh, rha;
        for (int u = 0; u < P; u++) begin rh[u] = $urandom_range(1); rha[u] = $urandom_range(1); end
        h_i <= rh; ha_i <= rha;
      end
      w_layer_i <= LW'($urandom); w_set_i <= DW'($urandom); w_first_i <= 1'($urandom);
      iter_end_i <= 1'($urandom); w_it_i <= 1'($urandom); noth_i <= 2'($urandom);
      ol_i <= (OTH*LW)'({$urandom, $urandom}); osh_i <= (OTH*LZ)'({$urandom, $urandom});
      par_bad_i <= 1'($urandom); par_first_i <= 1'($urandom); unit_it_i <= 1'($urandom);
      // drop the discarded speculative units of a codeword after its last decision
      while (uq.size() > 0 && uq[0].spec && uq[0].cw <= cur - 1 && dec_cyc(uq[0].cw, cw_last[uq[0].cw]) <= cyc)
        void'(uq.pop_front());
      while (uq.size() > 0 && uq[0].spec && uq[0].cw == cur && dec_cyc(cur, cw_last[cur]) <= cyc)
        void'(uq.pop_front());
      // codeword switch: after the last iter_end write of cur
      if (iend_cyc.exists(cur) && iend_cyc[cur].exists(cw_last[cur]) && clr_done.exists(cur)) begin
        clr_ok_cyc  = dec_cyc(cur, cw_last[cur]) + longint'($urandom_range(2) == 0 ? $urandom_range(1, 2) : 0);
        mode_ok_cyc = dec_cyc(cur, cw_last[cur]) + 1;
        cur++;
        gen_next();
      end
      // cw_clr and mode of cur
      if (cur < n_cw_gen && !clr_done.exists(cur) && cyc >= clr_ok_cyc) begin
        cw_clr_i <= 1'b1;
        clr_done[cur] = 1'b1;
        sref = '0; hchg_ref = 0; chg_ref = 1'b0;
      end
      if (cur < n_cw_gen && cyc >= mode_ok_cyc) mode_i <= 2'(cw_mode[cur]);
      // unit
      if (uq.size() > 0 && unit_ok(uq[0]) && $urandom_range(99) < upct) begin
        uop_t x = uq.pop_front();
        par_valid_i <= 1'b1; par_bad_i <= x.bad; par_first_i <= x.first; unit_it_i <= x.tag;
        pb_ref[x.tag] = x.bad | (pb_ref[x.tag] & ~x.first);
        owner[x.tag] = '{cw: x.cw, it: x.it, spec: x.spec, valid: 1'b1};
        uiss[x.id] = 1'b1;
        n_units++; n_spec += x.spec;
      end
      // write
      if (wq.size() > 0 && write_ok(wq[0]) && $urandom_range(99) >= gpct) begin
        wop_t x = wq.pop_front();
        logic [OTH*LW-1:0] olv;
        logic [OTH*LZ-1:0] osv;
        for (int k = 0; k < OTH; k++) begin
          olv[k*LW +: LW] = LW'(WR_OL[x.e][k]);
          osv[k*LZ +: LZ] = LZ'(WR_OSH[x.e][k]);
        end
        if (x.it > 0 && dec_cyc(x.cw, x.it - 1) > cyc) n_nowait++;
        w_valid_i <= 1'b1; w_layer_i <= LW'(x.L); w_set_i <= DW'(x.g); w_first_i <= x.first; h_i <= x.h;
        ha_i <= x.ha; noth_i <= 2'(WR_NOTH[x.e]); ol_i <= olv; osh_i <= osv; iter_end_i <= x.iend; w_it_i <= x.tag;
        ref_write(x);
        hchg_ref += popc(x.h ^ x.ha);
        if (hchg_ref > 2 ** HCHG_W - 1) hchg_ref = 2 ** HCHG_W - 1;
        chg_ref |= (x.h ^ x.ha) != '0;
        n_writes++; n_first += x.first;
        if (x.iend) begin
          gexp_t ge = gq.pop_front();
          dexp_t de;
          bit sz;
          if (ge.cw != x.cw || ge.it != x.it) $fatal(1, "TB: expectation order (cw %0d it %0d vs %0d %0d)",
                                                    ge.cw, ge.it, x.cw, x.it);
          iend_cyc[x.cw][x.it] = cyc;
          sz = sref == '0;
          de.cyc = cyc + ET_LAT; de.cw = x.cw; de.it = x.it; de.s = sref; de.sz = sz;
          de.etb = ~pb_ref[x.tag] & ~chg_ref; de.hchg = hchg_ref; de.cnt = $countones(sref);
          de.stop = (cw_mode[x.cw] == 1) ? sz : (cw_mode[x.cw] == 2) ? de.etb : 1'b0;
          chg_ref = 1'b0;
          if (ge.gold) begin
            if (ge.s != sref || ge.etb != de.etb || ge.hchg != de.hchg)
              c_ref.fail($sformatf("cw %0d it %0d: reference S %s golden (ones %0d/%0d), etb %b/%b, hchg %0d/%0d",
                                   x.cw, x.it, ge.s == sref ? "==" : "!=", $countones(sref), $countones(ge.s),
                                   de.etb, ge.etb, de.hchg, ge.hchg));
            else c_ref.pass();
            // the DUT is compared with the golden values
            de.s = ge.s; de.sz = ge.s == '0; de.cnt = $countones(ge.s); de.etb = ge.etb; de.hchg = ge.hchg;
            de.stop = (cw_mode[x.cw] == 1) ? de.sz : (cw_mode[x.cw] == 2) ? de.etb : 1'b0;
            if (de.stop != ge.stop_g) c_gstop.fail($sformatf("cw %0d it %0d: golden stops %b, stop by flags %b",
                                                           x.cw, x.it, ge.stop_g, de.stop));
            else c_gstop.pass();
          end
          dq.push_back(de);
          de.cyc = cyc + SPEC_NUNSAT_LAT;
          nq.push_back(de);
          n_r6 += x.it == cw_last[x.cw] && cw_r6[x.cw];
        end
      end
      step();
      if (cw_clr_i === 1'b1 && w_valid_i === 1'b1) n_clr_same++;
      busy = uq.size() > 0 || wq.size() > 0 || dq.size() > 0 || nq.size() > 0 || nframe_left > 0 ||
             cur < n_cw_gen;
      if (cyc > 64'd400_000_000) $fatal(1, "TB: schedule does not finish");
    end
  endtask

  // ---------------------------------------------------------------- checker
  function automatic bit dut_s(int r, int i);
    return dut.snap_q[(r*D + i % D)*P + i / D];
  endfunction

  always @(negedge clk) begin
    if (rst_n) begin
      if (dq.size() > 0 && dq[0].cyc == cyc) begin
        automatic dexp_t x = dq.pop_front();
        if (dec_valid_o !== 1'b1) c_dv.fail($sformatf("cycle %0d: dec_valid_o=%b expected 1 (cw %0d it %0d)", cyc,
                                                        dec_valid_o, x.cw, x.it));
        else begin
          automatic int nbad = 0, first_bad = -1;
          c_dv.pass();
          n_dec++; n_sz += x.sz; n_etb += x.etb; n_stop += x.stop;
          for (int k = 0; k < NS; k++)
            if (dut_s(k / Z, k % Z) !== x.s[k]) begin nbad++; if (first_bad < 0) first_bad = k; end
          if (nbad != 0) c_s.fail($sformatf("cw %0d it %0d: %0d S bits differ, first check %0d", x.cw, x.it, nbad,
                                            first_bad));
          else c_s.pass();
          if (synd_zero_o !== x.sz) c_sz.fail($sformatf("cw %0d it %0d: synd_zero %b exp %b", x.cw, x.it,
                                                         synd_zero_o, x.sz));
          else c_sz.pass();
          if (etb_ok_o !== x.etb) c_etb.fail($sformatf("cw %0d it %0d: etb_ok %b exp %b", x.cw, x.it, etb_ok_o,
                                                        x.etb));
          else c_etb.pass();
          if (stop_o !== x.stop) c_stop.fail($sformatf("cw %0d it %0d: stop %b exp %b (mode %0d)", x.cw, x.it,
                                                        stop_o, x.stop, mode_i));
          else c_stop.pass();
          if ($isunknown(hchg_o) || int'(hchg_o) != x.hchg)
            c_hchg.fail($sformatf("cw %0d it %0d: hchg %0d exp %0d", x.cw, x.it, hchg_o, x.hchg));
          else c_hchg.pass();
        end
      end else begin
        if (dec_valid_o !== 1'b0) c_dv.fail($sformatf("cycle %0d: dec_valid_o=%b expected 0", cyc, dec_valid_o));
        else c_dv.pass();
      end
      if (nq.size() > 0 && nq[0].cyc == cyc) begin
        automatic dexp_t x = nq.pop_front();
        if (nunsat_valid_o !== 1'b1) c_nv.fail($sformatf("cycle %0d: nunsat_valid_o=%b expected 1", cyc,
                                                           nunsat_valid_o));
        else begin
          c_nv.pass();
          if ($isunknown(nunsat_o) || int'(nunsat_o) != x.cnt)
            c_ns.fail($sformatf("cw %0d it %0d: nunsat %0d exp %0d", x.cw, x.it, nunsat_o, x.cnt));
          else c_ns.pass();
        end
      end else begin
        if (nunsat_valid_o !== 1'b0) c_nv.fail($sformatf("cycle %0d: nunsat_valid_o=%b expected 0", cyc,
                                                           nunsat_valid_o));
        else c_nv.pass();
      end
    end
  end

  task automatic main();
    string dir = "../../model/code", tlc = "../../data/params/tlc_cui2021.txt";
    int unsigned seed;
    int kind = 15, nch = 4, nrf = 4, nrcw = 50;
    real alpha[4] = '{2.15, 2.6, 3.4, 2.6};
    int  lev[4] = '{7, 7, 7, 1};
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("MODE=%d", mode_tb));
    void'($value$plusargs("KIND=%d", kind));
    void'($value$plusargs("NCH=%d", nch));
    void'($value$plusargs("NRF=%d", nrf));
    void'($value$plusargs("NRCW=%d", nrcw));
    void'($value$plusargs("CHSEED=%d", chseed));
    void'($value$plusargs("UPCT=%d", upct));
    void'($value$plusargs("GPCT=%d", gpct));
    void'($value$plusargs("NOWAIT=%d", nowait_pct));
    void'($value$plusargs("CODE_DIR=%s", dir));
    void'($value$plusargs("TLC=%s", tlc));
    $display("tb_et_unit: code %s Z %0d MB %0d P %0d D %0d ET_LAT %0d mode %0d format (%0d,%0d,%0d) AUPD %0d seed %0d kind %0d nch %0d nrf %0d nrcw %0d chseed %0d upct %0d gpct %0d nowait %0d",
             CODE_NAME, Z, MB, P, D, ET_LAT, mode_tb, W_CH, W_M, W_A, AUPD, seed, kind, nch, nrf, nrcw, chseed, upct,
             gpct, nowait_pct);
    if (D * P != Z) $fatal(1, "P=%0d does not divide Z=%0d", P, Z);
    if (dut.LATENCY !== ET_LAT || dut.NUNSAT_LAT !== SPEC_NUNSAT_LAT)
      c_lat.fail($sformatf("LATENCY=%0d NUNSAT_LAT=%0d, spec %0d %0d", dut.LATENCY, dut.NUNSAT_LAT, ET_LAT,
                           SPEC_NUNSAT_LAT));
    else c_lat.pass();
    g = fr_open(dir);
    if (mode_tb == 1) begin
      if (kind & 1) for (int k = 0; k < N_SAT; k++) begin fl_kind.push_back(FK_SAT); fl_k.push_back(k); end
      if (kind & 2) for (int k = 0; k < N_DEG2; k++) begin fl_kind.push_back(FK_DEG2); fl_k.push_back(k); end
      if (kind & 4) begin
        for (int i = 0; i < 4; i++) begin
          ch[i] = gd_ch_open(tlc, 30, 3000, alpha[i], 0, 15, 2.0, lev[i], 2, W_CH, 3.0, CHMAX < 15 ? CHMAX : 15);
          if (ch[i] == null) $fatal(1, "DPI_OPEN channel %s", tlc);
        end
        for (int k = 0; k < nch; k++) begin fl_kind.push_back(FK_CH); fl_k.push_back(k); end
      end
      if (kind & 8) for (int k = 0; k < nrf; k++) begin fl_kind.push_back(FK_RND); fl_k.push_back(k); end
      nframe_left = fl_kind.size();
    end else begin
      nframe_left = nrcw;
    end
    repeat (3) @(posedge clk);
    rst_n <= 1'b1;
    step();
    play();
    repeat (MB + 8) step();
    $display("STATS codewords=%0d frames=%0d writes=%0d first_writes=%0d units=%0d spec_units=%0d decisions=%0d synd_zero=%0d etb_ok=%0d stop=%0d cap_ends_R6=%0d nowait_writes=%0d clr_with_write=%0d cycles=%0d",
             n_cw_gen, n_frames, n_writes, n_first, n_units, n_spec, n_dec, n_sz, n_etb, n_stop, n_r6, n_nowait,
             n_clr_same, cyc);
    // the golden-only checkers exist in MODE 1 (a checker with 0 checks fails the report)
    if (mode_tb == 1) void'(tb_final_report('{c_dv, c_s, c_sz, c_etb, c_stop, c_hchg, c_nv, c_ns, c_ref, c_gstop, c_lat}));
    else              void'(tb_final_report('{c_dv, c_s, c_sz, c_etb, c_stop, c_hchg, c_nv, c_ns, c_lat}));
    if (mode_tb == 1 && (kind & 4)) foreach (ch[i]) gd_ch_close(ch[i]);
    gd_close(g);
    $finish;
  endtask

  initial main();
endmodule
