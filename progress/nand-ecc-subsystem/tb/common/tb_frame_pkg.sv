// tb_frame_pkg: golden context and frame generation for the trace replay testbenches of IP1 (N4-3 cnu_array,
// vnu_array, N4-5 et_unit). Depends on gdpi_pkg (tb/dpi) and the code package ldpc_code_pkg of the file list.
//
// fr_open: golden context of the code (QC table <code_dir>/qc_<CODE_NAME>.txt) with the edge order of every
//          layer set to the RTL ROM read order (RD_COL, g_cfg_order), so that the trace edge j of layer L is the
//          read slot j and the golden min1 position idx is the RTL slot (ties: first in ROM order).
// fr_cfg:  decoder config (wc, wm, wa), NMS nms/16, iteration cap, ET mode, APP update rule.
// Frames (LLR in [-CHMAX, CHMAX], CHMAX = 2^(wc-1) - 1, codeword from random information bits):
//   FK_SAT  (7 frames, as data/README.md d_sat): |LLR| CHMAX / CHMAX-1 without errors, CHMAX with 1, 4, 16, 64
//           strong errors at p = (i * 2654435761 + 17) mod n, |LLR| CHMAX-2..CHMAX with 8 errors at
//           (1000 i + 7) mod n. Config: ET none, 8 iterations (Q and APP saturation).
//   FK_DEG2 (16 frames, as d_deg2): hard +-min(15, CHMAX), errors on the dual-diagonal parity columns
//           p_r + p_{r+1} (r = 1..6) at lane 0 and Z/2, chain p1..p7 and p0 + p1 at lane 0 and Z-1.
//           Config: ET-A, 20 iterations.
//   FK_CH   channel frame (gd_frame, TLC fit 30 days 3000 P/E, alpha from a list, 7 or 1 sense levels),
//           seed/stream recorded by the caller
//   FK_RND  random: per bit |LLR| uniform 0..CHMAX, wrong sign with probability pf (0..10 %), some erasures
package tb_frame_pkg;
  import gdpi_pkg::*;
  import ldpc_code_pkg::CODE_NAME, ldpc_code_pkg::MB, ldpc_code_pkg::NB, ldpc_code_pkg::Z,
         ldpc_code_pkg::LAYER_DC, ldpc_code_pkg::LAYER_BASE, ldpc_code_pkg::RD_COL;

  localparam int FK_SAT = 0, FK_DEG2 = 1, FK_CH = 2, FK_RND = 3;
  localparam int N_SAT = 7, N_DEG2 = 16;

  function automatic chandle fr_open(string code_dir);
    chandle g;
    g = gd_open($sformatf("%s/qc_%s.txt", code_dir, CODE_NAME));
    if (g == null) $fatal(1, "DPI_OPEN cannot open the QC table of code %s in %s", CODE_NAME, code_dir);
    for (int L = 0; L < MB; L++) begin
      int cols[], chk[];
      cols = new[LAYER_DC[L]];
      chk  = new[LAYER_DC[L]];
      foreach (cols[j]) cols[j] = RD_COL[LAYER_BASE[L] + j];
      if (gd_cfg_order(g, L, cols) != 0) $fatal(1, "gd_cfg_order rejected the ROM order of layer %0d", L);
      if (gd_layer_order(g, L, chk) != LAYER_DC[L]) $fatal(1, "gd_layer_order layer %0d", L);
      foreach (chk[j]) if (chk[j] != cols[j]) $fatal(1, "golden edge order != ROM order, layer %0d", L);
    end
    return g;
  endfunction

  function automatic void fr_cfg(chandle g, int wc, int wm, int wa, int nms, int iters, int et, int aupd);
    if (gd_cfg(g, wc, wm, wa, DF_NMS, nms, iters, et, aupd) != 0)
      $fatal(1, "gd_cfg rejected (%0d,%0d,%0d) nms %0d iters %0d et %0d aupd %0d", wc, wm, wa, nms, iters, et, aupd);
  endfunction

  // random codeword (information bits from the calling process RNG)
  function automatic void fr_cw(chandle g, ref byte cw[]);
    byte u[];
    u  = new[gd_info(g, G_K)];
    cw = new[gd_info(g, G_N)];
    foreach (u[i]) u[i] = byte'($urandom_range(1));
    if (gd_encode(g, u, cw) != 0) $fatal(1, "gd_encode failed");
  endfunction

  function automatic void hard_llr(byte cw[], int a, ref byte l[]);
    foreach (cw[i]) l[i] = byte'(cw[i] ? -a : a);
  endfunction

  // directional frame k of set FK_SAT / FK_DEG2; returns a tag, sets the config fields it needs
  function automatic string fr_dir(chandle g, int kind, int k, int chmax, ref byte l[], output int iters,
                                   output int et);
    byte cw[];
    int n, a2, p0;
    string tag;
    fr_cw(g, cw);
    n  = cw.size();
    l  = new[n];
    a2 = chmax < 15 ? chmax : 15;
    p0 = NB - MB;
    if (kind == FK_SAT) begin
      int nerr[4] = '{1, 4, 16, 64};
      iters = 8;
      et = DF_ET_NONE;
      case (k)
        0: begin hard_llr(cw, chmax, l); tag = "max-noerr"; end
        1: begin hard_llr(cw, chmax - 1, l); tag = "max-1-noerr"; end
        2, 3, 4, 5: begin
          hard_llr(cw, chmax, l);
          for (int i = 0; i < nerr[k-2]; i++) begin
            int p = int'((longint'(i) * 64'd2654435761 + 64'd17) % longint'(n));
            l[p] = byte'(cw[p] ? chmax : -chmax);
          end
          tag = $sformatf("max-%0derr", nerr[k-2]);
        end
        default: begin
          foreach (cw[i]) l[i] = byte'((cw[i] ? -1 : 1) * (chmax - 2 + i % 3));
          for (int i = 0; i < 8; i++) begin
            int p = (1000 * i + 7) % n;
            l[p] = -l[p];
          end
          tag = "mag-2..max-8err";
        end
      endcase
    end else begin
      iters = 20;
      et = DF_ET_A;
      hard_llr(cw, a2, l);
      if (k < 12) begin
        int r = 1 + k / 2, lane = (k % 2) ? Z / 2 : 0;
        l[(p0 + r) * Z + lane]     = -l[(p0 + r) * Z + lane];
        l[(p0 + r + 1) * Z + lane] = -l[(p0 + r + 1) * Z + lane];
        tag = $sformatf("p%0d+p%0d-lane%0d", r, r + 1, lane);
      end else begin
        int lane = (k % 2) ? Z - 1 : 0;
        if (k < 14) begin
          for (int r = 1; r <= MB - 1; r++) l[(p0 + r) * Z + lane] = -l[(p0 + r) * Z + lane];
          tag = $sformatf("chain-p1..p%0d-lane%0d", MB - 1, lane);
        end else begin
          l[p0 * Z + lane]       = -l[p0 * Z + lane];
          l[(p0 + 1) * Z + lane] = -l[(p0 + 1) * Z + lane];
          tag = $sformatf("p0+p1-lane%0d", lane);
        end
      end
    end
    return tag;
  endfunction

  // random LLR frame: pf_pm = wrong-sign probability in 1/1000, erasure probability 1 %
  function automatic void fr_rnd(chandle g, int chmax, int pf_pm, ref byte l[]);
    byte cw[];
    fr_cw(g, cw);
    l = new[cw.size()];
    foreach (cw[i]) begin
      int m = $urandom_range(chmax), s = cw[i] ? -1 : 1;
      if ($urandom_range(999) < pf_pm) s = -s;
      if ($urandom_range(99) == 0) m = 0;
      l[i] = byte'(s * m);
    end
  endfunction

endpackage
