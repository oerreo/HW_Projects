// tb_dpi_smoke: Questa DPI-C connection test of the golden wrapper tb/dpi/gdpi.c (model/src/gapi.c), N4-0.
//
// The whole golden decoder of the t8 code (4 x 12, Z 8) is called through DPI on 8 channel frames built
// through DPI (gd_frame: TLC fit channel, 7 sense levels, the frame of tools/fer.c) and every result is
// compared with the values the native C build of the same sources prints (model/tests/tn4.c "DPIREF"
// lines, make test): FNV-1a hashes of the LLR, codeword and hard decisions, iterations, ok, unsatisfied
// checks, hard changes. Further connection checks (values from the golden itself, checked for
// consistency across DPI calls and against definitions):
//   info      code sizes and the default IP1 configuration through gd_info
//   decode    trace decode = plain decode, last traced iteration hard = output hard, syndrome of the
//             output (count and bit vector) = returned synd, ET flags of the trace (etb), G2 sums
//   unit      gd_shift_fwd on a ramp (lane i = blk[(i + s) mod Z]), gd_shift_inv inverts it, gd_cnu on one
//             check of the trace = traced check state, gd_rsel / gd_app_upd = traced R_new / lane_out
//   g6g7      gd_pack_bits, gd_status, gd_llr_sat(_vec) against ip1_arch.md 8.3 / numeric.md 4.1
//   order     gd_cfg_order with a reversed order: same hard / iterations / hchg, idx = position in order
// Plusargs: +CODE=<qc table> (default ../../model/code/qc_t8.txt), +TLC=<parameter table>.
`timescale 1ns / 1ps
module tb_dpi_smoke;
  import tb_util_pkg::*;
  import gdpi_pkg::*;

  tb_checker c_ref = new("ref"), c_info = new("info"), c_dec = new("decode"), c_unit = new("unit"),
             c_g67 = new("g6g7"), c_ord = new("order");

  // reference values: model/tests/tn4.c DPIREF lines (t8, IP1 default, channel alpha 3.4, seed 0x4E34)
  typedef struct { int unsigned llr, cw, hard; int iters, ok, synd, hchg, err; } ref_t;
  ref_t REF[8] = '{
    '{32'hfd1332e5, 32'h873e877c, 32'h873e877c,  1, 1, 0,  4, 0},
    '{32'h74bdbb25, 32'h5a2c9a2f, 32'h5a2c9a2f,  1, 1, 0,  5, 0},
    '{32'he42072a8, 32'h03bcbd39, 32'h03bcbd39,  1, 1, 0,  3, 0},
    '{32'h0c72eef6, 32'hd6a84d61, 32'hda3114b4, 20, 0, 8, 48, 1},
    '{32'hd4a0486e, 32'h41a91776, 32'h41a91776,  1, 1, 0,  1, 0},
    '{32'hb381f8a9, 32'hbaa10b35, 32'hbaa10b35,  1, 1, 0,  5, 0},
    '{32'h74f63013, 32'he7cbcb11, 32'he7cbcb11,  3, 1, 0, 17, 0},
    '{32'h5ebac002, 32'hb11d72e7, 32'hb11d72e7,  1, 1, 0,  3, 0}};

  task automatic chk(tb_checker c, string what, longint got, longint exp);
    if (got !== exp) c.fail($sformatf("%s got %0d exp %0d", what, got, exp));
    else c.pass();
  endtask

  // the test body is an automatic task (block-local variables with initialisers)
  task automatic main();
    string code_path = "../../model/code/qc_t8.txt", tlc_path = "../../data/params/tlc_cui2021.txt";
    chandle g, h;
    int n, k, m, Z, mb, f;
    byte llr[], hard[], hard2[], cw[], u[], q[], s[];
    void'($value$plusargs("CODE=%s", code_path));
    void'($value$plusargs("TLC=%s", tlc_path));
    g = gd_open(code_path);
    h = gd_ch_open(tlc_path, 30, 3000, 3.4, 0, 15, 2.0, 7, 2, 6, 3.0, 15);
    if (g == null || h == null) $fatal(1, "DPI_OPEN cannot open %s or %s", code_path, tlc_path);
    n = gd_info(g, G_N); k = gd_info(g, G_K); m = gd_info(g, G_M); Z = gd_info(g, G_Z); mb = gd_info(g, G_MB);
    chk(c_info, "n", n, 96); chk(c_info, "k", k, 64); chk(c_info, "m", m, 32); chk(c_info, "Z", Z, 8);
    chk(c_info, "mb", mb, 4); chk(c_info, "nb", gd_info(g, G_NB), 12); chk(c_info, "iters", gd_info(g, G_ITERS), 20);
    chk(c_info, "wc", gd_info(g, G_WC), 6); chk(c_info, "wm", gd_info(g, G_WM), 7); chk(c_info, "wa", gd_info(g, G_WA), 8);
    chk(c_info, "aupd", gd_info(g, G_AUPD), 1); chk(c_info, "et", gd_info(g, G_ET), 1);
    llr = new[n]; hard = new[n]; hard2 = new[n]; cw = new[n]; u = new[k + 64]; q = new[n]; s = new[m];

    for (f = 0; f < 8; f++) begin
      int iters, synd, ok, iters2, synd2, ok2, hc, err, nun, it, st[];
      ok = gd_frame(g, h, 64'h4E34, longint'(f), 0, u, cw, q, llr);
      chk(c_ref, $sformatf("f%0d frame rc", f), ok, 0);
      chk(c_ref, $sformatf("f%0d llr hash", f), gd_hash(llr, n), REF[f].llr);
      chk(c_ref, $sformatf("f%0d cw hash", f), gd_hash(cw, n), REF[f].cw);
      ok = gd_decode(g, llr, hard, iters, synd);
      hc = gd_hchg(g);
      err = 0;
      for (int i = 0; i < n; i++) if (hard[i] != cw[i]) err = 1;
      chk(c_ref, $sformatf("f%0d hard hash", f), gd_hash(hard, n), REF[f].hard);
      chk(c_ref, $sformatf("f%0d iters", f), iters, REF[f].iters);
      chk(c_ref, $sformatf("f%0d ok", f), ok, REF[f].ok);
      chk(c_ref, $sformatf("f%0d synd", f), synd, REF[f].synd);
      chk(c_ref, $sformatf("f%0d hchg", f), hc, REF[f].hchg);
      chk(c_ref, $sformatf("f%0d err", f), err, REF[f].err);
      $display("DPI smoke frame %0d: iters %0d ok %0d synd %0d hchg %0d hard %08x (codeword %s)", f, iters, ok,
               synd, hc, gd_hash(hard, n), err ? "NOT recovered" : "recovered");
      // consistency through DPI
      ok2 = gd_decode_trace(g, llr, hard2, iters2, synd2);
      chk(c_dec, "trace ok", ok2, ok); chk(c_dec, "trace iters", iters2, iters); chk(c_dec, "trace synd", synd2, synd);
      chk(c_dec, "trace hash", gd_hash(hard2, n), gd_hash(hard, n));
      chk(c_dec, "syndrome", gd_syndrome(g, hard), synd);
      nun = gd_syndrome_vec(g, hard, s);
      chk(c_dec, "syndrome_vec count", nun, synd);
      begin
        int c1 = 0;
        for (int i = 0; i < m; i++) c1 += s[i];
        chk(c_dec, "syndrome_vec bits", c1, synd);
      end
      begin
        shortint app[];
        byte th[];
        int sum = 0;
        app = new[n]; th = new[n]; st = new[4];
        chk(c_dec, "tr_iter rc", gd_tr_iter(g, iters - 1, app, th), n);
        chk(c_dec, "tr_iter hard", gd_hash(th, n), gd_hash(hard, n));
        for (it = 0; it < iters; it++) begin
          void'(gd_tr_etb(g, it, st));
          sum += st[2];
          chk(c_dec, "etb cumulative", st[3], sum);
        end
        chk(c_dec, "hchg sum", sum, hc);
        if (ok) begin   // ET-A stop: the last iteration's syndrome is zero
          chk(c_dec, "ET-A stop", synd, 0);
        end
      end
      // unit kernels on the first check of layer 0, iteration 0 of the trace
      if (f == 6) begin
        int dc, cols[], stc[];
        shortint li[], ro[], qq[], rn[], lo[], f1[], f2[], blk[], lane[], back[];
        byte ix[], sg[], par[];
        cols = new[16];
        dc = gd_layer_cols(g, 0, cols);
        li = new[Z * dc]; ro = new[Z * dc]; qq = new[dc]; rn = new[Z * dc]; lo = new[Z * dc];
        f1 = new[Z]; f2 = new[Z]; ix = new[Z]; sg = new[Z]; par = new[Z]; stc = new[5];
        void'(gd_tr_layer(g, 1, 0, G_LI, li)); void'(gd_tr_layer(g, 1, 0, G_ROLD, ro));
        void'(gd_tr_layer(g, 1, 0, G_RNEW, rn)); void'(gd_tr_layer(g, 1, 0, G_LO, lo));
        void'(gd_tr_cn(g, 1, 0, f1, f2, ix, sg)); void'(gd_tr_par(g, 1, 0, par));
        for (int i = 0; i < Z; i++) begin
          shortint a1[], r1[];
          a1 = new[dc]; r1 = new[dc];
          for (int j = 0; j < dc; j++) begin a1[j] = li[i*dc + j]; r1[j] = ro[i*dc + j]; end
          chk(c_unit, "cnu rc", gd_cnu(g, dc, a1, r1, qq, stc), 0);
          chk(c_unit, "cnu f1", stc[0], f1[i]); chk(c_unit, "cnu f2", stc[1], f2[i]);
          chk(c_unit, "cnu idx", stc[2], ix[i]); chk(c_unit, "cnu sgn", stc[3], sg[i]); chk(c_unit, "cnu par", stc[4], par[i]);
          for (int j = 0; j < dc; j++) begin
            int r = gd_rsel(stc[0], stc[1], stc[2], stc[3], qq[j] < 0, j);
            chk(c_unit, "rsel", r, rn[i*dc + j]);
            chk(c_unit, "app_upd", gd_app_upd(g, li[i*dc + j], ro[i*dc + j], qq[j], r), lo[i*dc + j]);
          end
        end
        blk = new[Z]; lane = new[Z]; back = new[Z];
        for (int sh = 0; sh < Z; sh++) begin
          for (int i = 0; i < Z; i++) blk[i] = shortint'(100 + i);
          void'(gd_shift_fwd(Z, sh, blk, lane));
          for (int i = 0; i < Z; i++) chk(c_unit, "shift_fwd", lane[i], 100 + (i + sh) % Z);
          void'(gd_shift_inv(Z, sh, lane, back));
          for (int i = 0; i < Z; i++) chk(c_unit, "shift_inv", back[i], blk[i]);
        end
      end
    end

    // G6, G7
    begin
      byte bits[], by[], vin[], vout[];
      int unsigned w0, w1;
      bits = new[16]; by = new[2];
      for (int i = 0; i < 16; i++) bits[i] = byte'((16'h8421 >> i) & 1);
      chk(c_g67, "pack rc", gd_pack_bits(bits, 16, by), 0);
      chk(c_g67, "pack b0", (int'(by[0]) & 'hFF), 'h21);
      chk(c_g67, "pack b1", (int'(by[1]) & 'hFF), 'h84);
      gd_status(20, 1, 0, 1234, 0, w0, w1);
      chk(c_g67, "status w0", w0, 32'h54); chk(c_g67, "status w1", w1, 1234);
      gd_status(63, 0, 1024, 32'h1000000, 1, w0, w1);
      chk(c_g67, "status w0 max", w0, 32'h0400_00BF); chk(c_g67, "status w1 sat", w1, 32'hFF_FFFF);
      vin = new[256]; vout = new[256];
      for (int x = -128; x < 128; x++) begin
        vin[x + 128] = byte'(x);
        chk(c_g67, "llr_sat", gd_llr_sat(x, 6), x > 31 ? 31 : (x < -31 ? -31 : x));
      end
      chk(c_g67, "llr_sat_vec count", gd_llr_sat_vec(vin, 256, 6, vout), 256 - 63);
      for (int x = 0; x < 256; x++) chk(c_g67, "llr_sat_vec value", vout[x], gd_llr_sat(vin[x], 6));
    end

    // G4 through DPI: reversed order on every layer
    begin
      int iters_a, synd_a, ok_a, hc_a, iters_b, synd_b, ok_b, cols[], rc[], dc;
      shortint f1[], f2[];
      byte ix[], sg[], ha[];
      void'(gd_frame(g, h, 64'h4E34, 64'd3, 0, u, cw, q, llr));
      ok_a = gd_decode(g, llr, hard, iters_a, synd_a);
      hc_a = gd_hchg(g);
      for (int L = 0; L < mb; L++) begin
        cols = new[16];
        dc = gd_layer_cols(g, L, cols);
        rc = new[dc];
        for (int j = 0; j < dc; j++) rc[j] = cols[dc - 1 - j];
        chk(c_ord, "cfg_order rc", gd_cfg_order(g, L, rc), 0);
        void'(gd_layer_order(g, L, cols));
        for (int j = 0; j < dc; j++) chk(c_ord, "layer_order", cols[j], rc[j]);
      end
      ok_b = gd_decode_trace(g, llr, hard2, iters_b, synd_b);
      chk(c_ord, "ordered ok", ok_b, ok_a); chk(c_ord, "ordered iters", iters_b, iters_a);
      chk(c_ord, "ordered synd", synd_b, synd_a); chk(c_ord, "ordered hchg", gd_hchg(g), hc_a);
      chk(c_ord, "ordered hard", gd_hash(hard2, n), gd_hash(hard, n));
      // idx is a position in the active order: the traced lane of slot idx has the minimum |Q|
      f1 = new[Z]; f2 = new[Z]; ix = new[Z]; sg = new[Z];
      begin
        shortint qv[];
        dc = gd_layer_order(g, 0, cols);
        qv = new[Z * dc];
        void'(gd_tr_layer(g, 0, 0, G_Q, qv));
        void'(gd_tr_cn(g, 0, 0, f1, f2, ix, sg));
        for (int i = 0; i < Z; i++) begin
          int mn = 1000, at = -1;
          for (int j = 0; j < dc; j++) begin
            int a = qv[i*dc + j] < 0 ? -qv[i*dc + j] : qv[i*dc + j];
            if (a < mn) begin mn = a; at = j; end
          end
          chk(c_ord, "ordered idx = first min in order", ix[i], at);
        end
      end
      chk(c_ord, "reset", gd_cfg_order(g, -1, cols), 0);
    end
    gd_ch_close(h);
    gd_close(g);
    void'(tb_final_report('{c_ref, c_info, c_dec, c_unit, c_g67, c_ord}));
    $finish;
  endtask

  initial main();
endmodule
