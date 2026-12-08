// tb_llr_gen: llr_gen (rtl/l1/llr_gen.sv, N4-11, docs/spec/ip2_arch.md 2, 4.2) against the golden LLR map and the
// DDR beat format.
//
// Stimulus: segments (as calls of the top: format and table fixed, llr_gen drained in between), each NCW codewords
// of N = NB*Z cells packed into 64-bit beats of the segment's format (ip2_arch.md 2; unused lanes of the last beat
// and fmt 2 bits [63:60] filled with random bits, which must be ignored). Kinds (cycled per format, then random):
//   chan   golden channel frame gd_frame(seed, stream) (TLC fit 30 days 3000 P/E, page / levels / alpha from a list):
//          fmt 2 cells = q, table = gd_ch_llr(q) (llr_map full[q]); fmt 1 cells = gd_ch_reg(q), table = gd_ch_lut(r)
//          (lut[r], only channels with <= 16 read regions); expected lanes = the frame's LLRs from gd_frame
//          (golden llr_map). Table entries the channel does not use are random.
//   sweep  sweep table (entry i = (base + i) mod 2^W_CH - 2^(W_CH-1), base advancing: every W_CH-bit value incl.
//          -2^(W_CH-1) at every entry over the run), cell j = (j + offset) mod 16 / 64 (every index)
//   rnd    random table, uniform random cells
//   int8   fmt 0: uniform random bytes (all 256 values), sweep of all 256 values; passed through unchanged
// Expected lane of a cell (fmt 1 / 2, random table) = sign extension of table[index] (the definition of the map);
// for chan the golden value itself, with the cross-check table[index] == golden LLR (checker gold).
// Driver: input valid with +VPCT percent, output ready with +RPCT percent (backpressure), beats held while not taken.
// Checkers
//   lane    every output handshake: all LPB lanes equal the next expected lanes (cell order across codewords)
//   hs      every cycle out_valid_o and in_ready_o equal the spec rule on the TB's lane count n (ip2_arch.md 4.2):
//           out_valid = n >= LPB, in_ready = (n - LPB * out_handshake) < LPB, n += valid cells of an accepted beat
//   gold    chan frames: table[index of the cell] == golden LLR of the cell
//   end     every expected lane delivered, nothing extra, n = 0 between segments
//   cov     every (fmt, index) cell value and every table value (2^W_CH) delivered; output backpressure seen; with
//           +TPUT=1 (VPCT = RPCT = 100) the input is never held when the format's cells per beat K <= LPB
// Plusargs: +SEED +NSEG +NCWMAX +VPCT +RPCT +TPUT +PCH (percent chan kind)
`timescale 1ns / 1ps
module tb_llr_gen #(
  parameter int W_CH = ldpc_pkg::W_CH,
  parameter int LPB  = (ldpc_code_pkg::Z % 16 == 0) ? 16 : 8
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;
  import tb_frame_pkg::*;
  import ldpc_code_pkg::Z, ldpc_code_pkg::NB, ldpc_code_pkg::CODE_NAME;

  localparam int N    = NB * Z;
  localparam int CHM  = (1 << (W_CH - 1)) - 1;
  localparam int NV   = 1 << W_CH;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  int cyc = 0;
  always @(posedge clk) cyc <= cyc + 1;

  logic [1:0]          fmt = 2'd0;
  logic [64*W_CH-1:0]  lut = '0;
  logic                in_valid = 1'b0, in_ready, out_valid, out_ready = 1'b0;
  logic [63:0]         in_data = '0;
  logic [LPB*8-1:0]    out_data;

  llr_gen #(.Z(Z), .NB(NB), .W_CH(W_CH), .LPB(LPB)) dut (
    .clk, .rst_n, .fmt_i (fmt), .lut_i (lut),
    .in_valid_i (in_valid), .in_ready_o (in_ready), .in_data_i (in_data),
    .out_valid_o (out_valid), .out_ready_i (out_ready), .out_data_o (out_data));

  tb_checker c_lane = new("lane"), c_hs = new("hs"), c_gold = new("gold"), c_end = new("end"), c_cov = new("cov");

  int vpct = 90, rpct = 80, tput = 0, nseg = 30, ncwmax = 3, pch = 40;
  chandle g;
  chandle ch [$];
  int     ch_nreg [$], ch_npt [$];

  // ---------------- queues between generator, driver and monitor ----------------
  logic [63:0] bq [$];        // beats to send
  int          kvq [$];       // valid cells of each beat (monitor)
  byte         expq [$];      // expected output lanes
  int          n_lanes = 0, n_beats_in = 0, n_beats_out = 0, n_bp = 0, n_hold = 0;
  bit          seen_idx [3][64];
  bit          seen_val [3][256];
  int          kind_cnt [string];

  function automatic int kof(int f);
    return f == 1 ? 16 : f == 2 ? 10 : 8;
  endfunction
  function automatic int wof(int f);
    return f == 1 ? 4 : f == 2 ? 6 : 8;
  endfunction

  // table entry i as int8
  function automatic int lut_val(int i);
    return int'($signed(lut[i*W_CH +: W_CH]));
  endfunction

  // sweep tables: entry i = value (base + i) mod 2^W_CH (offset), base advancing per sweep segment of the format,
  // so that every table value goes through every lane position over the run
  int lut_base [3];
  function automatic void sweep_lut(int f);
    int m = (f == 1) ? 16 : 64;
    for (int i = 0; i < 64; i++) lut[i*W_CH +: W_CH] = W_CH'(((lut_base[f] + i) % NV) - (CHM + 1));
    lut_base[f] += m;
  endfunction

  function automatic void rand_lut();
    for (int i = 0; i < 64; i++) begin
      int u = $urandom_range(9);
      int v = (u == 0) ? -(CHM + 1) : (u == 1) ? CHM : (u == 2) ? -CHM : int'($urandom_range(NV - 1)) - (CHM + 1);
      lut[i*W_CH +: W_CH] = W_CH'(v);
    end
  endfunction

  // pack one codeword's cells (index or byte per cell) into beats of format f
  function automatic void pack_cw(int f, int cv[]);
    int k = kof(f), w = wof(f), nb = (N + k - 1) / k;
    for (int b = 0; b < nb; b++) begin
      logic [63:0] d = {$urandom, $urandom};
      int kv = (N - b * k < k) ? N - b * k : k;
      for (int l = 0; l < kv; l++) begin
        logic [7:0] x = 8'(cv[b * k + l]);
        for (int t = 0; t < w; t++) d[w * l + t] = x[t];
      end
      bq.push_back(d);
      kvq.push_back(kv);
    end
  endfunction

  // one codeword of the segment; returns the kind name
  function automatic string gen_cw(int f, string kind, int sh, int ci);
    int cv[];
    byte e[];
    cv = new[N];
    e    = new[N];
    if (f == 0) begin
      foreach (cv[j]) cv[j] = (kind == "sweep") ? (j + sh) % 256 : $urandom_range(255);
      foreach (cv[j]) e[j] = byte'(cv[j]);
    end else if (kind == "chan") begin
      byte u[], cw[], q[], l[];
      u = new[gd_info(g, G_K)]; cw = new[N]; q = new[N]; l = new[N];
      if (gd_frame(g, ch[ci], 64'(sh) * 7919 + 11, 64'($urandom), 0, u, cw, q, l) != 0) $fatal(1, "TB_GOLDEN gd_frame");
      foreach (cv[j]) begin
        cv[j] = (f == 2) ? int'(q[j]) : gd_ch_reg(ch[ci], int'(q[j]));
        e[j] = l[j];
        if (lut_val(cv[j]) == int'(l[j])) c_gold.pass();
        else c_gold.fail($sformatf("fmt %0d cv %0d: q %0d index %0d table %0d golden LLR %0d", f, j, q[j], cv[j],
                                   lut_val(cv[j]), l[j]));
      end
    end else begin
      int m = (f == 1) ? 16 : 64;
      foreach (cv[j]) cv[j] = (kind == "sweep") ? (j + sh) % m : $urandom_range(m - 1);
      foreach (cv[j]) e[j] = byte'(lut_val(cv[j]));
    end
    foreach (cv[j]) begin
      seen_idx[f][cv[j] & 63] = 1;
      seen_val[f][int'(e[j]) & 255] = 1;
      expq.push_back(e[j]);
    end
    pack_cw(f, cv);
    return kind;
  endfunction

  // ---------------- driver (posedge, NBA) ----------------
  always @(posedge clk) if (rst_n) begin
    if (!(in_valid && !in_ready)) begin
      if (in_valid && in_ready) void'(bq.pop_front());
      if (bq.size() > 0 && $urandom_range(99) < vpct) begin
        in_valid <= 1'b1;
        in_data  <= bq[0];
      end else begin
        in_valid <= 1'b0;
        in_data  <= {$urandom, $urandom};
      end
    end
    out_ready <= $urandom_range(99) < rpct;
  end

  // ---------------- monitor (negedge) ----------------
  int mn = 0;          // lanes held by the DUT (spec model)
  always @(negedge clk) if (rst_n) begin
    automatic bit ohs = out_valid && out_ready, ihs = in_valid && in_ready;
    automatic int na = mn - (ohs ? LPB : 0);
    automatic bit ev = mn >= LPB, er = (mn - ((ev && out_ready) ? LPB : 0)) < LPB;
    if (out_valid === ev && in_ready === er) c_hs.pass();
    else c_hs.fail($sformatf("cycle %0d: n %0d out_valid %b in_ready %b, spec %b %b (fmt %0d)", cyc, mn, out_valid,
                             in_ready, ev, er, fmt));
    if (out_valid && !out_ready) n_bp++;
    if (tput && in_valid && !in_ready && kof(int'(fmt)) <= LPB) n_hold++;
    if (ohs) begin
      automatic int nb = 0;
      n_beats_out++;
      for (int i = 0; i < LPB; i++) begin
        automatic byte x = out_data[8*i +: 8];
        if (expq.size() == 0) begin nb++; continue; end
        if (x !== expq[0]) begin
          if (nb < 3) $display("  lane %0d: got %0d exp %0d", i, x, expq[0]);
          nb++;
        end
        void'(expq.pop_front());
        n_lanes++;
      end
      if (nb == 0) c_lane.pass();
      else c_lane.fail($sformatf("cycle %0d: output beat %0d: %0d of %0d lanes differ (fmt %0d)", cyc, n_beats_out,
                                 nb, LPB, fmt));
    end
    if (ihs) begin
      n_beats_in++;
      na += kvq.pop_front();
    end
    mn = na;
  end

  // ---------------- main ----------------
  initial begin
    automatic string kinds[3][$];
    automatic int    seed;
    automatic string tlc = "../../data/params/tlc_cui2021.txt";
    // channel list: page, levels, alpha
    automatic int  pg[6] = '{0, 0, 1, 2, 2, 1};
    automatic int  lv[6] = '{7, 3, 7, 3, 7, 1};
    automatic real al[6] = '{3.0, 2.6, 3.4, 3.0, 2.8, 3.2};
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("NSEG=%d", nseg));
    void'($value$plusargs("NCWMAX=%d", ncwmax));
    void'($value$plusargs("VPCT=%d", vpct));
    void'($value$plusargs("RPCT=%d", rpct));
    void'($value$plusargs("TPUT=%d", tput));
    void'($value$plusargs("PCH=%d", pch));
    $display("tb_llr_gen: code %s Z %0d NB %0d N %0d W_CH %0d LPB %0d seed %0d segments %0d ncwmax %0d VPCT %0d RPCT %0d",
             CODE_NAME, Z, NB, N, W_CH, LPB, seed, nseg, ncwmax, vpct, rpct);
    g = fr_open("../../model/code");
    foreach (pg[i]) begin
      automatic chandle h = gd_ch_open(tlc, 30, 3000, al[i], pg[i], 15, 2.0, lv[i], 2, W_CH, 3.0, CHM < 15 ? CHM : 15);
      if (h == null) $fatal(1, "TB_GOLDEN gd_ch_open page %0d levels %0d", pg[i], lv[i]);
      ch.push_back(h);
      ch_nreg.push_back(gd_ch_info(h, CH_NREG));
      ch_npt.push_back(gd_ch_info(h, CH_NPT));
      $display("channel %0d: page %0d levels %0d alpha %.1f: grid regions %0d, read regions %0d", i, pg[i], lv[i], al[i],
               ch_npt[i] + 1, ch_nreg[i]);
    end
    kinds[0] = '{"int8", "sweep"};
    kinds[1] = '{"sweep", "chan", "rnd"};
    kinds[2] = '{"sweep", "chan", "rnd"};
    repeat (3) @(posedge clk);
    rst_n <= 1'b1;
    for (int s = 0; s < nseg; s++) begin
      automatic int f = (s < 9) ? s % 3 : $urandom_range(2);
      automatic int ncw = $urandom_range(1, ncwmax);
      automatic string kind;
      automatic int ci = -1;
      if (s < 9) kind = kinds[f][(s / 3) % kinds[f].size()];
      else if (f == 0) kind = kinds[0][$urandom_range(1)];
      else kind = ($urandom_range(99) < pch) ? "chan" : ($urandom_range(99) < 70) ? "sweep" : "rnd";
      // segment set-up while the DUT is idle: format and table
      @(posedge clk);
      fmt <= 2'(f);
      if (kind == "sweep") sweep_lut(f); else rand_lut();
      if (kind == "chan") begin
        // a channel usable for the format (fmt 1: <= 16 read regions)
        do ci = $urandom_range(ch.size() - 1); while (f == 1 && ch_nreg[ci] > 16);
        for (int i = 0; i < 64; i++) begin
          automatic int v = (f == 2) ? ((i <= ch_npt[ci]) ? gd_ch_llr(ch[ci], i) : 999)
                           : ((i < ch_nreg[ci]) ? gd_ch_lut(ch[ci], i) : 999);
          if (v != 999) lut[i*W_CH +: W_CH] = W_CH'(v);
        end
      end
      @(posedge clk);
      for (int k = 0; k < ncw; k++) begin
        automatic string kn = gen_cw(f, kind, $urandom_range(255), ci);
        kn = $sformatf("fmt%0d_%s", f, kn);
        if (kind_cnt.exists(kn)) kind_cnt[kn]++; else kind_cnt[kn] = 1;
      end
      // drain
      begin
        automatic int t0 = cyc;
        while ((bq.size() != 0 || expq.size() != 0 || in_valid) && cyc - t0 < 100 * N) @(posedge clk);
      end
      repeat (3) @(posedge clk);
      @(negedge clk);
      if (expq.size() == 0 && bq.size() == 0 && mn == 0 && !out_valid) c_end.pass();
      else c_end.fail($sformatf("segment %0d (fmt %0d %s): %0d lanes / %0d beats left, n %0d", s, f, kind, expq.size(),
                                bq.size(), mn));
      expq.delete(); bq.delete(); kvq.delete(); mn = 0;
    end
    // coverage
    for (int f = 1; f <= 2; f++)
      for (int i = 0; i < (f == 1 ? 16 : 64); i++)
        if (!seen_idx[f][i]) begin c_cov.fail($sformatf("fmt %0d index %0d never sent", f, i)); break; end
    c_cov.pass();
    for (int f = 1; f <= 2; f++)
      for (int v = -(CHM + 1); v <= CHM; v++)
        if (!seen_val[f][v & 255]) begin c_cov.fail($sformatf("fmt %0d table value %0d never delivered", f, v)); break; end
    c_cov.pass();
    for (int v = 0; v < 256; v++)
      if (!seen_val[0][v]) begin c_cov.fail($sformatf("fmt 0 byte %0d never delivered", v)); break; end
    c_cov.pass();
    if (rpct < 100 && n_bp == 0) c_cov.fail("no output backpressure");
    else c_cov.pass();
    if (tput && n_hold != 0) c_cov.fail($sformatf("TPUT: input held in %0d cycles", n_hold));
    else c_cov.pass();
    begin
      automatic string ks = "KINDS";
      foreach (kind_cnt[k]) ks = {ks, $sformatf(" %s=%0d", k, kind_cnt[k])};
      $display("%s", ks);
    end
    $display("tb_llr_gen: lane values compared %0d, input beats %0d, output beats %0d, backpressure cycles %0d", n_lanes,
             n_beats_in, n_beats_out, n_bp);
    foreach (ch[i]) gd_ch_close(ch[i]);
    gd_close(g);
    void'(tb_final_report('{c_lane, c_hs, c_gold, c_end, c_cov}));
    $finish;
  end
endmodule
