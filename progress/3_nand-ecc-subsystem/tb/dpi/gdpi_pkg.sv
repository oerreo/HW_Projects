// gdpi_pkg: DPI-C imports of the golden API wrapper tb/dpi/gdpi.c (model/src/gapi.h). Compiled with
// DPI=1 in sim/tests/<name>.cfg. Function list, sizes and intended users: tb/dpi/README.md.
//
// Handles: chandle from gd_open (code + decoder config) and gd_ch_open (channel). Arrays: SV dynamic or
// fixed unpacked arrays with at least the listed number of elements (n = gd_info(g, G_N), m = G_M,
// k = G_K, Z = G_Z, dc = layer degree); byte = int8 (LLR) or 0/1 bits, shortint = int16 lane values.
// A too-small array returns -1. Outputs go through inout arrays (sized by the caller).
package gdpi_pkg;

  // gd_info keys (gapi.h)
  localparam int G_N = 0, G_K = 1, G_M = 2, G_MB = 3, G_NB = 4, G_Z = 5, G_NEDGE = 6, G_DCMAX = 7,
                 G_DVMAX = 8, G_ITERS = 9, G_WC = 10, G_WM = 11, G_WA = 12, G_AUPD = 13, G_ET = 14;
  // trace kinds
  localparam int G_LI = 0, G_Q = 1, G_ROLD = 2, G_RNEW = 3, G_LO = 4;
  // decoder config constants
  localparam int DF_NMS = 0, DF_OMS = 1, DF_ET_NONE = 0, DF_ET_A = 1, DF_ET_B = 2, DF_AUPD_SAT = 0,
                 DF_AUPD_EXACT = 1;

  // ---- context: QC table file -> handle (null on error); IP1 default config
  import "DPI-C" function chandle gd_open(input string qc_path);
  import "DPI-C" function void gd_close(input chandle g);
  import "DPI-C" function int gd_cfg(input chandle g, input int wc, input int wm, input int wa,
                                     input int corr, input int par, input int iters, input int et,
                                     input int aupd);
  import "DPI-C" function int gd_cfg_default(input chandle g);
  import "DPI-C" function int gd_info(input chandle g, input int what);
  import "DPI-C" function int gd_shift(input chandle g, input int r, input int c);
  import "DPI-C" function int gd_layer_cols(input chandle g, input int L, inout int cols[]);   // ascending, dc
  import "DPI-C" function int gd_layer_order(input chandle g, input int L, inout int cols[]);  // active, dc
  // G4: edge order of layer L (L = -1: ascending for all layers, cols ignored)
  import "DPI-C" function int gd_cfg_order(input chandle g, input int L, input int cols[]);

  // ---- decoder (returns ok, -1 on a size error), syndrome, encoder
  import "DPI-C" function int gd_decode(input chandle g, input byte llr[], inout byte hard[],
                                        output int iters, output int synd);
  import "DPI-C" function int gd_decode_trace(input chandle g, input byte llr[], inout byte hard[],
                                              output int iters, output int synd);
  import "DPI-C" function int gd_hchg(input chandle g);                                        // G2
  import "DPI-C" function int gd_syndrome(input chandle g, input byte x[]);
  import "DPI-C" function int gd_syndrome_vec(input chandle g, input byte x[], inout byte s[]); // G1, m
  import "DPI-C" function int gd_encode(input chandle g, input byte u[], inout byte cw[]);
  import "DPI-C" function int unsigned gd_hash(input byte b[], input int n);                  // FNV-1a 32

  // ---- trace (after gd_decode_trace); it 0-based, layer edge order = active order
  import "DPI-C" function int gd_tr_layer(input chandle g, input int it, input int L, input int kind,
                                          inout shortint v[]);                          // Z x dc
  import "DPI-C" function int gd_tr_lane(input chandle g, input int it, input int L, input int kind,
                                         input int j, inout shortint v[]);              // Z
  import "DPI-C" function int gd_tr_cn(input chandle g, input int it, input int L, inout shortint f1[],
                                       inout shortint f2[], inout byte idx[], inout byte sgn[]);  // Z each
  import "DPI-C" function int gd_tr_par(input chandle g, input int it, input int L, inout byte par[]);  // G3, Z
  // G3/G2: st[0] etb_sat, st[1] etb_chg, st[2] hard changes in the iteration, st[3] cumulative
  import "DPI-C" function int gd_tr_etb(input chandle g, input int it, inout int st[]);
  import "DPI-C" function int gd_tr_iter(input chandle g, input int it, inout shortint app[], inout byte hard[]);

  // ---- unit kernels
  import "DPI-C" function int gd_shift_fwd(input int Z, input int s, input shortint blk[], inout shortint lane[]);
  import "DPI-C" function int gd_shift_inv(input int Z, input int s, input shortint lane[], inout shortint blk[]);
  import "DPI-C" function int gd_corr(input chandle g, input int m);
  // st = {f1, f2, idx, sgn, par}
  import "DPI-C" function int gd_cnu(input chandle g, input int dc, input shortint a[], input shortint rold[],
                                     inout shortint q[], inout int st[]);
  import "DPI-C" pure function int gd_rsel(input int f1, input int f2, input int idx, input int sgn,
                                           input int sq, input int j);
  import "DPI-C" function int gd_app_upd(input chandle g, input int a, input int rold, input int q, input int rnew);

  // ---- G6, G7
  import "DPI-C" function int gd_pack_bits(input byte bits[], input int n, inout byte bytes[]);
  import "DPI-C" function void gd_status(input int iters, input int ok, input int nunsat, input int hchg,
                                         input int sat, output int unsigned w0, output int unsigned w1);
  import "DPI-C" pure function int gd_llr_sat(input int x, input int wc);
  import "DPI-C" function int gd_llr_sat_vec(input byte in_v[], input int n, input int wc, inout byte out_v[]);

  // ---- channel (TLC parameter table file) and frame (tools/fer.c frame, numeric.md 2)
  import "DPI-C" function chandle gd_ch_open(input string tlc_path, input int days, input int pe, input real alpha,
                                             input int page, input int G, input real step, input int levels,
                                             input int dstep, input int w, input real scale, input int hardA);
  import "DPI-C" function void gd_ch_close(input chandle h);
  import "DPI-C" function int gd_frame(input chandle g, input chandle h, input longint unsigned seed,
                                       input longint unsigned stream, input int zero_cw, inout byte u[],
                                       inout byte cw[], inout byte q[], inout byte llr[]);
  // channel tables (N4-11, IP2): g_ch_info keys, read region of grid region q, int8 LLR of q (full[q] =
  // llr_map), int8 LLR of read region r (lut[r]); -1 / -128 for an index outside the table
  localparam int CH_NPT = 0, CH_NREG = 1, CH_NSTATE = 2, CH_OTHER_BITS = 3, CH_LEVELS = 4;
  import "DPI-C" function int gd_ch_info(input chandle h, input int what);
  import "DPI-C" function int gd_ch_reg(input chandle h, input int q);
  import "DPI-C" function int gd_ch_llr(input chandle h, input int q);
  import "DPI-C" function int gd_ch_lut(input chandle h, input int r);

  // ---- RNG and cell sampler (N4-12, IP5 chan_emu): raw xoshiro128** words of rng_seed(seed, stream) (returns nw),
  // generator state s[0..3] after skip words (the channel part of gd_frame starts at skip = ceil(k / 32), 0 when
  // zero_cw), table T[s][j] (0 outside), state of a cell from its first word, grid region q of a cell
  import "DPI-C" function int gd_rng_words(input longint unsigned seed, input longint unsigned stream,
                                           inout int unsigned w[], input int nw);
  import "DPI-C" function int gd_rng_state(input longint unsigned seed, input longint unsigned stream,
                                           input int skip, inout int unsigned s[]);
  import "DPI-C" function int unsigned gd_ch_T(input chandle h, input int s, input int j);
  import "DPI-C" function int gd_ch_state(input chandle h, input int bit_v, input int unsigned r1);
  import "DPI-C" function int gd_ch_q(input chandle h, input int bit_v, input int unsigned r1, input int unsigned u);

endpackage
