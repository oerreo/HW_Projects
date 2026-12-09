// tb_fer_cmp: fer_cmp (rtl/l1/fer_cmp.sv, N4-13) against a TB reference model of the frame result and the counters
// (docs/spec/fer_arch.md 2.3, 3; model/tools/fer.c counter and stop rules).
//
// Runs (clr_i between runs, random nfr and max_fe, max_fe 0 = no limit in some runs). Frames per run: nfr plus up to 3
// extra frames (the frames a loop drains after a stop: their results come out but are not counted). Per frame: a
// random reference message (r stream, KB beats), the decoded information = reference XOR an error mask (kinds: no
// error, one bit, a few bits, a whole beat, random dense, all bits), then the status beat {word 1, word 0} with random
// iters 0..63, ok, nunsat (0 in about half the frames) and random junk in the other bits. Valid of each stream with
// +PH / +PR percent per cycle (data random while not valid).
// Checks (negedge): h_ready_o / r_ready_o against the frame position (information: each ready = the other stream's
// valid; status: h_ready_o = 1, r_ready_o = 0); fr_valid_o exactly one cycle after each status handshake and never
// otherwise, with fr_idx / nei / ok / iters / nunsat / fe / cnt of the model; wr_done_o exactly one cycle after the
// KB-th information handshake and after the status handshake; all counters, hit_o and frz_o every cycle against the
// model (the model updates the cycle after fr_valid_o).
// Watchdog: no handshake for 10,000 cycles while beats are queued ends the run (TB_TIMEOUT).
// Plusargs: +SEED +NRUN +NFMAX +PH +PR.
`timescale 1ns / 1ps
module tb_fer_cmp;
  import tb_util_pkg::*;
  import ldpc_code_pkg::CODE_NAME, ldpc_code_pkg::K;

  localparam int KB = K / 64, NEW = $clog2(K + 1);

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic           clr = 1'b0, h_valid = 1'b0, r_valid = 1'b0;
  logic [31:0]    nfr = '0, max_fe = '0;
  logic [63:0]    h_data = '0, r_data = '0;
  logic           h_ready, r_ready, wr_done, fr_valid, fr_ok, fr_fe, fr_cnt, hit, frz;
  logic [31:0]    fr_idx, c_fr, c_fe, c_fei, c_ud, c_ok;
  logic [NEW-1:0] fr_nei;
  logic [5:0]     fr_iters, c_itm;
  logic [10:0]    fr_nunsat;
  logic [47:0]    c_be;
  logic [39:0]    c_it;

  fer_cmp #(.K(K)) dut (
    .clk, .rst_n, .clr_i (clr), .nfr_i (nfr), .max_fe_i (max_fe),
    .h_valid_i (h_valid), .h_ready_o (h_ready), .h_data_i (h_data), .r_valid_i (r_valid), .r_ready_o (r_ready),
    .r_data_i (r_data), .wr_done_o (wr_done), .fr_valid_o (fr_valid), .fr_idx_o (fr_idx), .fr_nei_o (fr_nei),
    .fr_ok_o (fr_ok), .fr_iters_o (fr_iters), .fr_nunsat_o (fr_nunsat), .fr_fe_o (fr_fe), .fr_cnt_o (fr_cnt),
    .cnt_frames_o (c_fr), .cnt_fe_o (c_fe), .cnt_fe_info_o (c_fei), .cnt_undet_o (c_ud), .cnt_ok_o (c_ok),
    .cnt_be_o (c_be), .cnt_iters_o (c_it), .cnt_itmax_ok_o (c_itm), .hit_o (hit), .frz_o (frz));

  tb_checker c_rec = new("frame_result"), c_cnt = new("counters"), c_proto = new("protocol");

  typedef struct { int nei; bit ok; int iters; int nunsat; } fr_t;
  logic [63:0] hq[$], rq[$];
  fr_t         eq[$];              // expected frame results in order
  int          ph = 70, pr = 70;

  // ---- drivers (posedge)
  bit h_hs_n = 0, r_hs_n = 0;
  always @(posedge clk) if (rst_n) begin
    if (h_hs_n) void'(hq.pop_front());
    if (r_hs_n) void'(rq.pop_front());
    if (!h_valid || h_hs_n) begin
      if (hq.size() != 0 && $urandom_range(99) < ph) begin h_valid <= 1'b1; h_data <= hq[0]; end
      else begin h_valid <= 1'b0; h_data <= {$urandom, $urandom}; end
    end
    if (!r_valid || r_hs_n) begin
      if (rq.size() != 0 && $urandom_range(99) < pr) begin r_valid <= 1'b1; r_data <= rq[0]; end
      else begin r_valid <= 1'b0; r_data <= {$urandom, $urandom}; end
    end
  end

  // ---- model state
  longint m_fr, m_fe, m_fei, m_ud, m_ok, m_be, m_it;
  int     m_itm, m_idx, pos;               // pos: beat of the frame 0 .. KB
  bit     m_frz, m_hit;
  longint m_nfr, m_mfe;
  bit     exp_fr = 0, exp_wd = 0, upd = 0;
  fr_t    cur, last;
  bit     last_cnt;
  int     last_idx;
  longint cyc = 0, last_prog = 0;
  int     n_frames = 0, n_counted = 0, n_fe = 0;

  task automatic model_clear(longint n, longint mfe);
    m_fr = 0; m_fe = 0; m_fei = 0; m_ud = 0; m_ok = 0; m_be = 0; m_it = 0; m_itm = 0; m_idx = 0; pos = 0;
    m_frz = 0; m_hit = 0; m_nfr = n; m_mfe = mfe; exp_fr = 0; exp_wd = 0; upd = 0;
    cur.nei = 0;
  endtask

  always @(negedge clk) if (rst_n) begin
    automatic bit info = pos < KB;
    cyc++;
    h_hs_n = h_valid === 1'b1 && h_ready === 1'b1;
    r_hs_n = r_valid === 1'b1 && r_ready === 1'b1;
    if (clr === 1'b1) begin
      // DUT clears at the next posedge; nothing is in flight between runs
      h_hs_n = 0;
      r_hs_n = 0;
    end else begin
      // counters (state after the previous posedge)
      if (upd) begin
        if (last_cnt) begin
          automatic bit fe = last.nunsat != 0 || last.nei != 0;
          m_fr++; m_fe += fe; m_fei += (last.nei != 0); m_ud += (last.ok && fe); m_ok += last.ok; m_be += last.nei;
          m_it += last.iters;
          if (last.ok && last.iters > m_itm) m_itm = last.iters;
          if (m_fr == m_nfr || (m_mfe != 0 && m_fe >= m_mfe)) m_frz = 1;
          if (m_mfe != 0 && m_fe >= m_mfe) m_hit = 1;
          n_counted++;
        end
        upd = 0;
      end
      if (c_fr === 32'(m_fr) && c_fe === 32'(m_fe) && c_fei === 32'(m_fei) && c_ud === 32'(m_ud) && c_ok === 32'(m_ok) &&
          c_be === 48'(m_be) && c_it === 40'(m_it) && c_itm === 6'(m_itm) && hit === m_hit && frz === m_frz) c_cnt.pass();
      else c_cnt.fail($sformatf("cycle %0d: counters fr %0d fe %0d fei %0d ud %0d ok %0d be %0d it %0d itm %0d hit %b frz %b, expected %0d %0d %0d %0d %0d %0d %0d %0d %b %b",
                                cyc, c_fr, c_fe, c_fei, c_ud, c_ok, c_be, c_it, c_itm, hit, frz, m_fr, m_fe, m_fei, m_ud,
                                m_ok, m_be, m_it, m_itm, m_hit, m_frz));
      // record and wr_done of the previous cycle's handshakes
      if (fr_valid !== exp_fr) c_rec.fail($sformatf("cycle %0d: fr_valid_o %b, expected %b", cyc, fr_valid, exp_fr));
      else if (exp_fr) begin
        automatic bit fe = last.nunsat != 0 || last.nei != 0;
        if (fr_idx === 32'(last_idx) && fr_nei === NEW'(last.nei) && fr_ok === last.ok && fr_iters === 6'(last.iters) &&
            fr_nunsat === 11'(last.nunsat) && fr_fe === fe && fr_cnt === last_cnt) c_rec.pass();
        else c_rec.fail($sformatf("frame %0d: idx %0d nei %0d ok %b it %0d ns %0d fe %b cnt %b, expected %0d %0d %b %0d %0d %b %b",
                                  last_idx, fr_idx, fr_nei, fr_ok, fr_iters, fr_nunsat, fr_fe, fr_cnt, last_idx, last.nei,
                                  last.ok, last.iters, last.nunsat, fe, last_cnt));
        upd = 1;
      end
      if (wr_done === exp_wd) c_proto.pass();
      else c_proto.fail($sformatf("cycle %0d: wr_done_o %b, expected %b", cyc, wr_done, exp_wd));
      exp_fr = 0;
      exp_wd = 0;
      // readies
      if (h_ready === (info ? r_valid : 1'b1) && r_ready === (info ? h_valid : 1'b0)) c_proto.pass();
      else c_proto.fail($sformatf("cycle %0d: beat %0d h_ready %b r_ready %b (h_valid %b r_valid %b)", cyc, pos, h_ready,
                                  r_ready, h_valid, r_valid));
      // this cycle's handshakes
      if (info && h_hs_n && r_hs_n) begin
        for (int i = 0; i < 64; i++) cur.nei += (h_data[i] != r_data[i]);
        exp_wd = pos == KB - 1;
        pos++;
        last_prog = cyc;
      end else if (!info && h_hs_n) begin
        cur.ok = h_data[6];
        cur.iters = int'(h_data[5:0]);
        cur.nunsat = int'(h_data[26:16]);
        if (eq.size() == 0) c_rec.fail($sformatf("cycle %0d: status beat without a queued frame", cyc));
        else begin
          automatic fr_t e = eq.pop_front();
          if (e == cur) c_rec.pass();    // TB self-check: the beats it sent decode to its own record
          else c_rec.fail($sformatf("TB model frame %0d: nei %0d, queued %0d", m_idx, cur.nei, e.nei));
        end
        last = cur;
        last_cnt = !m_frz;
        last_idx = m_idx;
        m_idx++;
        n_frames++;
        if (cur.nunsat != 0 || cur.nei != 0) n_fe++;
        exp_fr = 1;
        exp_wd = 1;
        cur.nei = 0;
        pos = 0;
        last_prog = cyc;
      end else if (h_hs_n || r_hs_n) c_proto.fail($sformatf("cycle %0d: handshake on one stream only in the information part", cyc));
      if ((hq.size() != 0 || rq.size() != 0) && cyc - last_prog > 10000) begin
        c_proto.fail($sformatf("TB_TIMEOUT cycle %0d: no handshake for 10000 cycles", cyc));
        void'(tb_final_report('{c_rec, c_cnt, c_proto}));
        $finish;
      end
    end
  end

  task automatic queue_frame();
    fr_t e;
    int kind = $urandom_range(9);
    e.nei = 0;
    for (int b = 0; b < KB; b++) begin
      logic [63:0] r = {$urandom, $urandom}, m = '0;
      case (kind)
        0, 1, 2: m = '0;
        3: if (b == 0) m[$urandom_range(63)] = 1'b1;
        4: repeat ($urandom_range(1, 4)) m[$urandom_range(63)] = 1'b1;
        5: if (b == KB - 1) m = '1;
        6: m = '1;
        default: m = {$urandom, $urandom} & {$urandom, $urandom};
      endcase
      for (int i = 0; i < 64; i++) e.nei += m[i];
      rq.push_back(r);
      hq.push_back(r ^ m);
    end
    e.ok = $urandom_range(1);
    e.iters = $urandom_range(63);
    e.nunsat = ($urandom_range(1) == 0) ? 0 : $urandom_range(2047);
    hq.push_back({$urandom, 5'($urandom), 11'(e.nunsat), 9'($urandom), e.ok, 6'(e.iters)});
    eq.push_back(e);
  endtask

  initial begin
    automatic int nrun = 30, nfmax = 20, sd;
    sd = tb_seed_from_plusarg();
    void'($value$plusargs("NRUN=%d", nrun));
    void'($value$plusargs("NFMAX=%d", nfmax));
    void'($value$plusargs("PH=%d", ph));
    void'($value$plusargs("PR=%d", pr));
    $display("tb_fer_cmp: code %s K %0d KB %0d | seed %0d nrun %0d nfmax %0d ph %0d pr %0d", CODE_NAME, K, KB, sd, nrun,
             nfmax, ph, pr);
    repeat (3) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    for (int r = 0; r < nrun; r++) begin
      automatic int n = $urandom_range(1, nfmax), extra = $urandom_range(3);
      automatic int mfe = (r % 3 == 0) ? 0 : (r % 3 == 1) ? $urandom_range(1, n) : $urandom_range(1, 3);
      while (hq.size() != 0 || rq.size() != 0 || h_valid || r_valid) @(posedge clk);
      repeat (3) @(posedge clk);
      clr    <= 1'b1;
      nfr    <= 32'(n);
      max_fe <= 32'(mfe);
      @(negedge clk);
      model_clear(n, mfe);
      @(posedge clk);
      clr    <= 1'b0;
      nfr    <= $urandom;
      max_fe <= $urandom;
      for (int f = 0; f < n + extra; f++) queue_frame();
    end
    while ((hq.size() != 0 || rq.size() != 0) && cyc - last_prog <= 10000) @(posedge clk);
    repeat (5) @(posedge clk);
    $display("STATS runs %0d, frames %0d (counted %0d, with errors %0d), cycles %0d", nrun, n_frames, n_counted, n_fe, cyc);
    void'(tb_final_report('{c_rec, c_cnt, c_proto}));
    $finish;
  end
endmodule
