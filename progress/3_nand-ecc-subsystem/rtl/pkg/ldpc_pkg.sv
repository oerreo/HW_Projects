// ldpc_pkg: IP1 (LDPC layered min-sum decoder) format parameters and common constants
// (docs/spec/hierarchy.md 3.1, ip1_arch.md 2, numeric.md 4). Code-dependent constants (MB, NB, Z, E,
// ROM contents) are in the generated package ldpc_code_pkg (rtl/gen, model/tools/romgen.py).
// Lane count P and the derived D = Z / P are module parameters, not package constants.
// Packages cannot fail elaboration; every module that uses these constants checks the relations
// W_CH <= W_M <= W_A <= 15, 1 <= NMS_NUM <= 16, IDX_W >= clog2(DC_MAX), 1 <= SH_PIPE <= 2.
package ldpc_pkg;
  // ---- format (scope.md decision 2): (w_ch, w_m, w_a) = (6, 7, 8), NMS 12/16, EXACT APP update
  localparam int W_CH    = 6;    // channel LLR width
  localparam int W_M     = 7;    // Q and R width
  localparam int W_A     = 8;    // APP width
  localparam int NMS_NUM = 12;   // normalisation factor NMS_NUM / 16, f(m) = (m * NMS_NUM) >> 4
  localparam bit AUPD    = 1'b1; // 1 EXACT: APP = sat(d + R_new), d = a - R_old; 0 SAT: sat(sat(d) + R_new)

  // ---- derived magnitudes (numeric.md 4.1)
  localparam int CHMAX = 2 ** (W_CH - 1) - 1;          // 31: input LLR range, wider inputs saturate
  localparam int MMAX  = 2 ** (W_M - 1) - 1;           // 63: |Q| limit, CNU min initial value
  localparam int AMAX  = 2 ** (W_A - 1) - 1;           // 127: |APP| limit
  localparam int FMAX  = (MMAX * NMS_NUM) / 16;        // 47: largest |R|
  localparam int W_D   = W_A + 1;                      // d = a - R_old (|d| <= AMAX + FMAX)
  localparam int W_QE  = W_A + 2;                      // Q ring entry {ha, d}
  localparam int W_F   = W_M - 1;                      // corrected magnitude f1, f2 (0..FMAX)

  // ---- control (hierarchy.md 3.1)
  localparam int IDX_W       = 6;   // read slot / min1 position, >= clog2(DC_MAX)
  localparam int ITER_W      = 6;   // ITER_MAX 1..63
  localparam int ITER_MAX_DEF = 20; // ITER_MAX register reset value
  localparam int QD          = 64;  // Q ring depth (ip1_arch.md 4.4)
  localparam int SH_PIPE     = 1;   // read shifter registers (1..2)
  localparam int ET_LAT      = 3;   // last write -> ET decision [plan]

  // ---- status record fields (ip1_arch.md 8.3, golden g_status)
  localparam int NUNSAT_W = 11;     // 0..1024
  localparam int HCHG_W   = 24;     // saturates at 2^24 - 1

  // ET mode (FLAGS.et)
  localparam logic [1:0] ET_NONE = 2'd0, ET_A = 2'd1, ET_B = 2'd2;
endpackage
