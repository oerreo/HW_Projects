// tb_rom_chk: generated ROM package rtl/gen/ldpc_code_pkg_<code>.sv (model/tools/romgen.py) against the
// golden code table through DPI (tb/dpi/gdpi_pkg.sv), N4-0 "ROM 대조". Every entry is recomputed here in SV
// from gd_shift / gd_layer_cols only (not from the generator):
//   sizes     MB, NB, Z, LZ, N, K, E, DC_MAX, DV_MAX, OTH, LAYER_DC, LAYER_BASE
//   table     SHIFT[r][c] = gd_shift(r, c); CODE_HASH = FNV-1a 32 over the table as int16 little-endian
//   columns   FIRST_L / LAST_L (first / last layer containing the column), UNL_SH = (Z - S[LAST][c]) mod Z
//   read ROM  per layer: a permutation of the layer's columns in the split order (columns not in the
//             previous layer first, then the shared ones, ascending in each group; ip1_arch.md 6.1),
//             RD_SHF = S[r][c], RD_SHR = (S[r][c] - S[prev(r, c)][c]) mod Z with prev = the previous layer
//             of the column, cyclically, RD_FST = (r == FIRST_L[c])
//   write ROM per layer: the columns the next layer reads, in its read order, then the rest ascending;
//             WR_RPOS = read slot of the column in this layer, WR_NOTH / WR_OL / WR_OSH = the other layers of
//             the column ascending with (S[r2][c] - S[r][c]) mod Z, unused slots 0
//   golden    the read order is accepted by gd_cfg_order (G4) and decoding one frame in it gives the same
//             hard decisions, iterations and hard changes as ascending order
// Plusargs: +CODE_DIR=<dir> (default ../../model/code; the QC table is <dir>/qc_<CODE_NAME>.txt),
// +TLC=<parameter table>.
`timescale 1ns / 1ps
module tb_rom_chk;
  import tb_util_pkg::*;
  import gdpi_pkg::*;
  import ldpc_code_pkg::*;

  tb_checker c_size = new("sizes"), c_tab = new("table"), c_col = new("columns"), c_rd = new("read_rom"),
             c_wr = new("write_rom"), c_gold = new("golden");

  task automatic chk(tb_checker c, string what, longint got, longint exp);
    if (got !== exp) c.fail($sformatf("%s got %0d exp %0d", what, got, exp));
    else c.pass();
  endtask

  // the test body is an automatic task (block-local variables with initialisers)
  task automatic main();
    string dir = "../../model/code", tlc_path = "../../data/params/tlc_cui2021.txt";
    chandle g;
    int S[][], has[][], rd_ord[][], dcs[], first[], last[];
    int base;
    void'($value$plusargs("CODE_DIR=%s", dir));
    void'($value$plusargs("TLC=%s", tlc_path));
    g = gd_open($sformatf("%s/qc_%s.txt", dir, CODE_NAME));
    if (g == null) $fatal(1, "DPI_OPEN cannot open the table of %s", CODE_NAME);
    $display("ROM check of code %s: MB %0d NB %0d Z %0d E %0d", CODE_NAME, MB, NB, Z, E);

    // ---- sizes and table
    chk(c_size, "MB", MB, gd_info(g, G_MB)); chk(c_size, "NB", NB, gd_info(g, G_NB));
    chk(c_size, "Z", Z, gd_info(g, G_Z)); chk(c_size, "N", N, gd_info(g, G_N)); chk(c_size, "K", K, gd_info(g, G_K));
    chk(c_size, "LZ", LZ, Z > 1 ? $clog2(Z) : 1); chk(c_size, "E x Z", E * Z, gd_info(g, G_NEDGE));
    chk(c_size, "DC_MAX", DC_MAX, gd_info(g, G_DCMAX)); chk(c_size, "DV_MAX", DV_MAX, gd_info(g, G_DVMAX));
    chk(c_size, "OTH", OTH, DV_MAX > 1 ? DV_MAX - 1 : 1);
    S = new[MB]; has = new[MB]; dcs = new[MB]; rd_ord = new[MB];
    begin
      int unsigned h = 32'h811C9DC5;
      for (int r = 0; r < MB; r++) begin
        S[r] = new[NB]; has[r] = new[NB];
        for (int c = 0; c < NB; c++) begin
          logic [15:0] v;
          S[r][c] = gd_shift(g, r, c);
          has[r][c] = S[r][c] >= 0;
          chk(c_tab, $sformatf("SHIFT[%0d][%0d]", r, c), SHIFT[r][c], S[r][c]);
          v = 16'(S[r][c]);
          h = (h ^ v[7:0]) * 32'h01000193;
          h = (h ^ v[15:8]) * 32'h01000193;
        end
      end
      chk(c_tab, "CODE_HASH", CODE_HASH, h);
    end
    base = 0;
    for (int r = 0; r < MB; r++) begin
      int cols[];
      cols = new[NB];
      dcs[r] = gd_layer_cols(g, r, cols);
      chk(c_size, $sformatf("LAYER_DC[%0d]", r), LAYER_DC[r], dcs[r]);
      chk(c_size, $sformatf("LAYER_BASE[%0d]", r), LAYER_BASE[r], base);
      base += dcs[r];
    end
    chk(c_size, "E", E, base);

    // ---- per column
    first = new[NB]; last = new[NB];
    for (int c = 0; c < NB; c++) begin
      first[c] = -1; last[c] = -1;
      for (int r = 0; r < MB; r++) if (has[r][c]) begin
        if (first[c] < 0) first[c] = r;
        last[c] = r;
      end
      chk(c_col, $sformatf("FIRST_L[%0d]", c), FIRST_L[c], first[c]);
      chk(c_col, $sformatf("LAST_L[%0d]", c), LAST_L[c], last[c]);
      chk(c_col, $sformatf("UNL_SH[%0d]", c), UNL_SH[c], (Z - S[last[c]][c]) % Z);
    end

    // ---- read ROM: expected split order built here
    for (int r = 0; r < MB; r++) begin
      int p = (r + MB - 1) % MB, j = 0;
      rd_ord[r] = new[dcs[r]];
      for (int c = 0; c < NB; c++) if (has[r][c] && !has[p][c]) begin rd_ord[r][j] = c; j++; end
      for (int c = 0; c < NB; c++) if (has[r][c] && has[p][c]) begin rd_ord[r][j] = c; j++; end
      for (j = 0; j < dcs[r]; j++) begin
        int e = LAYER_BASE[r] + j, c = rd_ord[r][j], pr;
        pr = r;   // previous layer of column c, cyclically
        do pr = (pr + MB - 1) % MB; while (!has[pr][c]);
        chk(c_rd, $sformatf("RD_COL[%0d]", e), RD_COL[e], c);
        chk(c_rd, $sformatf("RD_SHF[%0d]", e), RD_SHF[e], S[r][c]);
        chk(c_rd, $sformatf("RD_SHR[%0d]", e), RD_SHR[e], (S[r][c] - S[pr][c] + Z) % Z);
        chk(c_rd, $sformatf("RD_FST[%0d]", e), RD_FST[e], r == first[c]);
      end
    end

    // ---- write ROM
    for (int r = 0; r < MB; r++) begin
      int nx = (r + 1) % MB, j = 0, w_ord[];
      w_ord = new[dcs[r]];
      for (int i = 0; i < dcs[nx]; i++) if (has[r][rd_ord[nx][i]]) begin w_ord[j] = rd_ord[nx][i]; j++; end
      for (int c = 0; c < NB; c++) if (has[r][c] && !has[nx][c]) begin w_ord[j] = c; j++; end
      chk(c_wr, $sformatf("layer %0d write count", r), j, dcs[r]);
      for (j = 0; j < dcs[r]; j++) begin
        int e = LAYER_BASE[r] + j, c = w_ord[j], rp = -1, k = 0;
        for (int i = 0; i < dcs[r]; i++) if (rd_ord[r][i] == c) rp = i;
        chk(c_wr, $sformatf("WR_COL[%0d]", e), WR_COL[e], c);
        chk(c_wr, $sformatf("WR_RPOS[%0d]", e), WR_RPOS[e], rp);
        for (int r2 = 0; r2 < MB; r2++) if (r2 != r && has[r2][c]) begin
          chk(c_wr, $sformatf("WR_OL[%0d][%0d]", e, k), WR_OL[e][k], r2);
          chk(c_wr, $sformatf("WR_OSH[%0d][%0d]", e, k), WR_OSH[e][k], (S[r2][c] - S[r][c] + Z) % Z);
          k++;
        end
        chk(c_wr, $sformatf("WR_NOTH[%0d]", e), WR_NOTH[e], k);
        for (; k < OTH; k++) begin
          chk(c_wr, $sformatf("WR_OL[%0d][%0d] unused", e, k), WR_OL[e][k], 0);
          chk(c_wr, $sformatf("WR_OSH[%0d][%0d] unused", e, k), WR_OSH[e][k], 0);
        end
      end
    end

    // ---- golden in the ROM read order (G4)
    begin
      chandle h = gd_ch_open(tlc_path, 30, 3000, 2.6, 0, 15, 2.0, 7, 2, 6, 3.0, 15);
      byte u[], cw[], q[], llr[], h0[], h1[];
      int it0, s0, ok0, hc0, it1, s1, ok1, none[];
      none = new[1];
      u = new[K + 64]; cw = new[N]; q = new[N]; llr = new[N]; h0 = new[N]; h1 = new[N];
      if (h == null) $fatal(1, "DPI_OPEN channel table");
      for (int f = 0; f < 4; f++) begin
        void'(gd_frame(g, h, 64'd77, longint'(f), 0, u, cw, q, llr));
        void'(gd_cfg_order(g, -1, none));
        ok0 = gd_decode(g, llr, h0, it0, s0);
        hc0 = gd_hchg(g);
        for (int r = 0; r < MB; r++) begin
          int o[];
          o = new[dcs[r]];
          for (int j = 0; j < dcs[r]; j++) o[j] = RD_COL[LAYER_BASE[r] + j];
          chk(c_gold, "cfg_order", gd_cfg_order(g, r, o), 0);
        end
        ok1 = gd_decode(g, llr, h1, it1, s1);
        chk(c_gold, "ok", ok1, ok0); chk(c_gold, "iters", it1, it0); chk(c_gold, "synd", s1, s0);
        chk(c_gold, "hchg", gd_hchg(g), hc0); chk(c_gold, "hard", gd_hash(h1, N), gd_hash(h0, N));
        $display("frame %0d: iters %0d ok %0d synd %0d hchg %0d in both orders", f, it0, ok0, s0, hc0);
      end
      gd_ch_close(h);
    end
    gd_close(g);
    void'(tb_final_report('{c_size, c_tab, c_col, c_rd, c_wr, c_gold}));
    $finish;
  endtask

  initial main();
endmodule
