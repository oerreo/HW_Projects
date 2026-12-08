// tb_dec_rom: dec_rom (rtl/l0/dec_rom.sv, N4-4) against two independent sources of the same table:
//   pkg   the generated package ldpc_code_pkg (rtl/gen/ldpc_code_pkg_<code>.sv; its values against the golden
//         code table are checked by tb/rom_chk)
//   text  the generated ROM text rtl/gen/ldpc_rom_<code>.txt (ORDER / ROM lines of docs/spec/ip1calc.txt [3]),
//         parsed here: ROM RD entries "c:[F]sf/sr", ROM WR entries "c@rpos[l>sh,...]", ROM UNLOAD
// The text and the package are first compared with each other (entry by entry), then every DUT output field
// of every address (all E read / write entries, all NB unload columns) is compared with both, in an ascending
// sweep, a descending sweep and NRAND random addresses (including addresses outside the table, which must give
// 0). Latency 1 is checked by comparing each cycle's outputs with the address applied one clock earlier.
// Inputs change at posedge (non-blocking), outputs are checked at negedge.
// Plusargs: +ROM=<ROM text> (default ../../rtl/gen/ldpc_rom_<CODE_NAME>.txt), +SEED, +NRAND.
`timescale 1ns / 1ps
module tb_dec_rom;
  import tb_util_pkg::*;
  import ldpc_code_pkg::*;

  parameter int IDX_W = ldpc_pkg::IDX_W;
  localparam int EW  = (E > 1) ? $clog2(E) : 1;
  localparam int CW  = (NB > 1) ? $clog2(NB) : 1;
  localparam int NOW = $clog2(OTH + 1);
  localparam int LW  = (MB > 1) ? $clog2(MB) : 1;

  tb_checker c_text = new("text_vs_pkg"), c_rd = new("rd_port"), c_wr = new("wr_port"), c_un = new("un_port");

  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic [EW-1:0]       rd_a = '0, wr_a = '0;
  logic [CW-1:0]       un_a = '0;
  logic [CW-1:0]       rd_col, wr_col;
  logic [LZ-1:0]       rd_shf, rd_shr, un_sh;
  logic                rd_fst;
  logic [IDX_W-1:0]    wr_rpos;
  logic [NOW-1:0]      wr_noth;
  logic [OTH*LW-1:0]   wr_ol;
  logic [OTH*LZ-1:0]   wr_osh;

  dec_rom #(.IDX_W(IDX_W)) dut (
    .clk (clk),
    .rd_a_i (rd_a), .rd_col_o (rd_col), .rd_shf_o (rd_shf), .rd_shr_o (rd_shr), .rd_fst_o (rd_fst),
    .wr_a_i (wr_a), .wr_col_o (wr_col), .wr_rpos_o (wr_rpos), .wr_noth_o (wr_noth), .wr_ol_o (wr_ol),
    .wr_osh_o (wr_osh), .un_a_i (un_a), .un_sh_o (un_sh)
  );

  // ---- ROM text, parsed
  int t_rcol[E], t_shf[E], t_shr[E], t_fst[E], t_wcol[E], t_rpos[E], t_noth[E], t_ol[E][OTH], t_osh[E][OTH];
  int t_unl[NB];
  int n_rd[MB], n_wr[MB];
  bit got_unl = 0;

  function automatic void split(string s, ref string tok[$]);
    string cur = "";
    tok.delete();
    for (int i = 0; i < s.len(); i++) begin
      byte ch = s[i];
      if (ch == " " || ch == "\n" || ch == "\t" || ch == "\r") begin
        if (cur.len() > 0) tok.push_back(cur);
        cur = "";
      end else cur = {cur, string'(ch)};
    end
    if (cur.len() > 0) tok.push_back(cur);
  endfunction

  task automatic read_text(string path);
    int fd = $fopen(path, "r");
    string line, tok[$];
    if (fd == 0) $fatal(1, "TB_FILE cannot open ROM text %s", path);
    foreach (n_rd[r]) begin n_rd[r] = 0; n_wr[r] = 0; end
    for (int e = 0; e < E; e++) for (int k = 0; k < OTH; k++) begin t_ol[e][k] = 0; t_osh[e][k] = 0; end
    while ($fgets(line, fd)) begin
      split(line, tok);
      if (tok.size() < 2 || tok[0] != "ROM") continue;
      if (tok[1] == "UNLOAD") begin
        int k = 0;
        foreach (tok[i]) if (i >= 2 && tok[i][0] >= "0" && tok[i][0] <= "9") begin
          if (k < NB) t_unl[k] = tok[i].atoi();
          k++;
        end
        // the line starts "ROM UNLOAD shift (Z - S[last][c]) mod Z per column: ..." -> skip non-numbers
        if (k != NB) c_text.fail($sformatf("UNLOAD has %0d numbers, NB %0d", k, NB)); else c_text.pass();
        got_unl = 1;
      end else if (tok[1] == "RD" || tok[1] == "WR") begin
        int r = tok[2].atoi();
        if (r < 0 || r >= MB) begin c_text.fail($sformatf("bad layer in '%s'", line)); continue; end
        for (int i = 3; i < tok.size(); i++) begin
          int s = i - 3, e = LAYER_BASE[r] + s, c, a, b, n;
          if (e >= E) begin c_text.fail($sformatf("entry %0d beyond E", e)); continue; end
          if (tok[1] == "RD") begin
            if ($sscanf(tok[i], "%d:F%d/%d", c, a, b) == 3)      t_fst[e] = 1;
            else if ($sscanf(tok[i], "%d:%d/%d", c, a, b) == 3) t_fst[e] = 0;
            else begin c_text.fail($sformatf("cannot parse RD token '%s'", tok[i])); continue; end
            t_rcol[e] = c; t_shf[e] = a; t_shr[e] = b;
            n_rd[r]++;
          end else begin
            int lb, rb;
            string inner, parts[$];
            if ($sscanf(tok[i], "%d@%d", c, a) != 2) begin c_text.fail($sformatf("cannot parse WR token '%s'", tok[i])); continue; end
            lb = -1; rb = -1;
            for (int q = 0; q < tok[i].len(); q++) begin
              if (tok[i][q] == "[") lb = q;
              if (tok[i][q] == "]") rb = q;
            end
            t_wcol[e] = c; t_rpos[e] = a;
            n = 0;
            if (lb >= 0 && rb > lb + 1) begin
              inner = tok[i].substr(lb + 1, rb - 1);
              for (int q = 0; q < inner.len(); q++) if (inner[q] == ",") inner[q] = " ";
              split(inner, parts);
              foreach (parts[p]) begin
                if ($sscanf(parts[p], "%d>%d", a, b) != 2) c_text.fail($sformatf("bad other-layer '%s'", parts[p]));
                else if (n < OTH) begin t_ol[e][n] = a; t_osh[e][n] = b; end
                n++;
              end
            end
            t_noth[e] = n;
            n_wr[r]++;
          end
        end
      end
    end
    $fclose(fd);
  endtask

  task automatic text_vs_pkg();
    if (!got_unl) c_text.fail("no ROM UNLOAD line");
    for (int r = 0; r < MB; r++) begin
      if (n_rd[r] != LAYER_DC[r]) c_text.fail($sformatf("layer %0d: %0d RD entries, LAYER_DC %0d", r, n_rd[r], LAYER_DC[r])); else c_text.pass();
      if (n_wr[r] != LAYER_DC[r]) c_text.fail($sformatf("layer %0d: %0d WR entries, LAYER_DC %0d", r, n_wr[r], LAYER_DC[r])); else c_text.pass();
    end
    for (int e = 0; e < E; e++) begin
      if ({t_rcol[e], t_shf[e], t_shr[e], t_fst[e]} !== {RD_COL[e], RD_SHF[e], RD_SHR[e], RD_FST[e]})
        c_text.fail($sformatf("RD entry %0d: text %0d %0d %0d %0d pkg %0d %0d %0d %0d", e, t_rcol[e], t_shf[e],
                    t_shr[e], t_fst[e], RD_COL[e], RD_SHF[e], RD_SHR[e], RD_FST[e]));
      else c_text.pass();
      if ({t_wcol[e], t_rpos[e], t_noth[e]} !== {WR_COL[e], WR_RPOS[e], WR_NOTH[e]})
        c_text.fail($sformatf("WR entry %0d: text %0d @%0d n%0d pkg %0d @%0d n%0d", e, t_wcol[e], t_rpos[e],
                    t_noth[e], WR_COL[e], WR_RPOS[e], WR_NOTH[e]));
      else c_text.pass();
      for (int k = 0; k < OTH; k++)
        if (t_ol[e][k] != WR_OL[e][k] || t_osh[e][k] != WR_OSH[e][k])
          c_text.fail($sformatf("WR entry %0d other %0d: text %0d>%0d pkg %0d>%0d", e, k, t_ol[e][k], t_osh[e][k],
                      WR_OL[e][k], WR_OSH[e][k]));
        else c_text.pass();
    end
    for (int c = 0; c < NB; c++)
      if (t_unl[c] != UNL_SH[c]) c_text.fail($sformatf("UNL_SH[%0d] text %0d pkg %0d", c, t_unl[c], UNL_SH[c]));
      else c_text.pass();
  endtask

  // ---- port checks against both sources (expected 0 outside the table)
  task automatic chk_rd(int e);
    longint exp_p[4], exp_t[4], got[4];
    got = '{rd_col, rd_shf, rd_shr, rd_fst};
    if (e < E) begin exp_p = '{RD_COL[e], RD_SHF[e], RD_SHR[e], RD_FST[e]}; exp_t = '{t_rcol[e], t_shf[e], t_shr[e], t_fst[e]}; end
    else begin exp_p = '{0, 0, 0, 0}; exp_t = exp_p; end
    if (got != exp_p || got != exp_t)
      c_rd.fail($sformatf("rd_a %0d: got col %0d shf %0d shr %0d fst %0d, pkg %0d %0d %0d %0d", e, got[0], got[1],
                got[2], got[3], exp_p[0], exp_p[1], exp_p[2], exp_p[3]));
    else c_rd.pass();
  endtask
  task automatic chk_wr(int e);
    bit bad = 0;
    longint gc = wr_col, gr = wr_rpos, gn = wr_noth;
    if (e < E) begin
      bad = (gc != WR_COL[e]) || (gr != WR_RPOS[e]) || (gn != WR_NOTH[e]) ||
            (gc != t_wcol[e]) || (gr != t_rpos[e]) || (gn != t_noth[e]);
      for (int k = 0; k < OTH; k++)
        bad |= (wr_ol[k*LW +: LW] != LW'(WR_OL[e][k])) || (wr_osh[k*LZ +: LZ] != LZ'(WR_OSH[e][k])) ||
               (32'(wr_ol[k*LW +: LW]) != t_ol[e][k]) || (32'(wr_osh[k*LZ +: LZ]) != t_osh[e][k]);
    end else bad = (wr_col != 0) || (wr_rpos != 0) || (wr_noth != 0) || (wr_ol != 0) || (wr_osh != 0);
    if (bad) c_wr.fail($sformatf("wr_a %0d: got col %0d rpos %0d noth %0d ol %h osh %h", e, wr_col, wr_rpos, wr_noth,
                       wr_ol, wr_osh));
    else c_wr.pass();
  endtask
  task automatic chk_un(int c);
    int exp = (c < NB) ? UNL_SH[c] : 0, expt = (c < NB) ? t_unl[c] : 0;
    if (un_sh != exp || un_sh != expt) c_un.fail($sformatf("un_a %0d: got %0d pkg %0d text %0d", c, un_sh, exp, expt));
    else c_un.pass();
  endtask

  // apply one address triple per clock; check the previous one at the negedge after the next clock
  int pa_rd = -1, pa_wr = -1, pa_un = -1;
  task automatic step(int ard, int awr, int aun);
    @(posedge clk);
    rd_a <= EW'(ard); wr_a <= EW'(awr); un_a <= CW'(aun);
    @(negedge clk);
    if (pa_rd >= 0) begin chk_rd(pa_rd); chk_wr(pa_wr); chk_un(pa_un); end
    pa_rd = ard; pa_wr = awr; pa_un = aun;
  endtask

  initial begin
    string path;
    int nrand = 10000;
    int unsigned seed;
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("NRAND=%d", nrand));
    path = $sformatf("../../rtl/gen/ldpc_rom_%s.txt", CODE_NAME);
    void'($value$plusargs("ROM=%s", path));
    $display("dec_rom check, code %s: E %0d NB %0d MB %0d OTH %0d LZ %0d, seed %0d, NRAND %0d", CODE_NAME, E, NB, MB,
             OTH, LZ, seed, nrand);
    read_text(path);
    text_vs_pkg();
    // ascending, descending (read and write ports offset so that different entries are seen together)
    for (int e = 0; e < E; e++) step(e, (e + E / 2) % E, e % NB);
    for (int e = E - 1; e >= 0; e--) step(e, E - 1 - e, (NB - 1 - (e % NB)));
    // addresses outside the table
    for (int e = E; e < (1 << EW); e++) step(e, e, (e % (1 << CW)) >= NB ? (e % (1 << CW)) : NB % (1 << CW));
    for (int c = NB; c < (1 << CW); c++) step(0, 0, c);
    // random (address range of the port, ~1/8 outside the table where the range allows)
    for (int i = 0; i < nrand; i++) step($urandom_range((1 << EW) - 1), $urandom_range((1 << EW) - 1),
                                         $urandom_range((1 << CW) - 1));
    step(0, 0, 0);
    void'(tb_final_report('{c_text, c_rd, c_wr, c_un}));
    $finish;
  end
endmodule
