// ldpc_dec_csr: register file and call control of the IP1 top ldpc_dec_top (L3), docs/spec/hierarchy.md 3.5,
// register map ip1_arch.md 8.1, call rules 8.2, DDR lengths 8.3, errors 8.4. Common frame: llm-pim-soc
// gemv_acc_csr (decided behaviour of pqc-ntt-ip l4_axi.md: done_sticky priority, W1C with set winning,
// undefined addresses read 0, WSTRB ignored).
//
// Input: the register access interface of axil_slave (one write and one read strobe per cycle, both from
// flip-flops). Every register action happens in the cycle of the strobe; a read in the same cycle as a write
// returns the state before that write. Registers are in the first 256 bytes, the LLR table (IP2, N4-11,
// ip2_arch.md 3, 6) in the next 256; address bits [1:0] are ignored.
//
//   0x00 ID         R      0x4C44_0002 ("LD", version 2: input formats and LLR table, N4-11)
//   0x04 CONFIG     R      [7:0] FCLK_MHZ, [11:8] W_CH, [15:12] W_M, [19:16] W_A, [23:20] log2 Z, [27:24] log2 P,
//                          [28] AUPD, [29] ET-A implemented (1), [30] input formats 1, 2 (llr_gen) implemented (1)
//   0x08 CTRL       W      bit0 start, [7:4] op (1 = DECODE; 2 FER loop reserved = BAD_OP); reads 0
//   0x0C STATUS     R      bit0 busy (check or call), bit1 done_sticky, bit2 err_any (ERR != 0)
//   0x10 ERR        R/W1C  bit0 START_BUSY, bit1 BAD_OP, bit2 BAD_DESC, bit3 MISALIGN, bit4 RD_RESP, bit5 WR_RESP,
//                          bit6 LLR_RANGE, bit7 LUT_BUSY (N4-11)
//   0x14 CYCLES     R      cycles of the last accepted call [31:0] (CTRL write s .. end e, check included)
//   0x18 RD_STALL   R      cycles of the last call in which the core could start a codeword but no LLR half was
//                          loaded (rd_stall_ev_i)
//   0x1C WR_STALL   R      cycles of the last call in which a core write waited for a hard RAM half (wr_stall_ev_i)
//   0x20 OPS        R      completed calls
//   0x24 CODE_ID    R      [7:0] MB, [15:8] NB, [20:16] NMS_NUM
//   0x28 CODE_HASH  R      FNV-1a 32 of the shift table (ldpc_code_pkg::CODE_HASH)
//   0x2C CYCLES_HI  R      CYCLES [63:32]
//   0x40 IN_ADDR    RW     LLR input (8-byte aligned)
//   0x44 OUT_ADDR   RW     hard output (8-byte aligned, used if out_en)
//   0x48 STAT_ADDR  RW     status records (8-byte aligned, used if stat_en)
//   0x4C NCW        RW     32 bits as written; legal 1..65535
//   0x50 ITER_MAX   RW     32 bits as written (reset 20); legal 1..63 (stored whole, like NCW, so that 64 or 65
//                          is rejected instead of aliasing to 0 or 1)
//   0x54 FLAGS      RW     [1:0] et (0 none, 1 ET-A, 2 ET-B, 3 = BAD_DESC), [2] out_en, [3] stat_en, [4] out_info,
//                          [6:5] fmt (input format: 0 int8 LLR, 1 read region 4 bit x 16, 2 grid region 6 bit x 10,
//                          3 = BAD_DESC, N4-11); [31:7] read 0 (reset 0x0D)
//   0x58 HCHG_TH    RW     32 bits (reset 4096)
//   0x60 LAST_ST0   R      status word 0 of the last finished codeword of the call (8.3)
//   0x64 LAST_ST1   R      status word 1
//   0x68 SUM_ITERS  R      sum of iters_used in the call
//   0x6C NFAIL      R      codewords with ok = 0
//   0x70 MAX_ITERS  R      [5:0] largest iters_used
//   0x74 NCW_DONE   R      finished codewords (progress)
//   0x78 NSUSP      R      codewords with ok = 1 and hchg >= HCHG_TH (HCHG_TH latched at the call start)
//   0x7C SUM_HCHG   R      sum of hchg, saturating at 2^32 - 1
//   0x100 + 4 i     RW     LUT[i], i = 0..63 (N4-11): W_CH-bit LLR of input index i (fmt 1: read region, fmt 2: grid
//   (LUT[i])               region). A write takes wr_data[7:0] as int8 x and stores the golden saturation
//                          sat(x, 2^(W_CH-1) - 1) (g_llr_sat: -2^(W_CH-1) is out of range too); an out-of-range x
//                          sets ERR.LLR_RANGE. Reads return the entry sign-extended to 32 bits. A LUT write while not
//                          idle (check or call running, except the call_end_i cycle) is ignored and sets ERR.LUT_BUSY.
//   other                  read 0, write ignored
//
// Call state (8.2). A CTRL write with start = 1 and op = 1 in cycle s while idle is accepted: the descriptor
// registers are latched into the op_* outputs (valid from s + 1 until the next accepted call), done_sticky,
// CYCLES, RD_STALL, WR_STALL and the result registers (0x60..0x7C) are cleared, STATUS.busy = 1 from s + 1.
// Check s + 1 .. v, v = s + C_CHK: in s + 1 the constant products (shift-add, no multiplier) and the 33-bit end
// addresses are computed from the latched values into one register stage; in v the verdict:
//   BAD_DESC  NCW 0 or > 65535, ITER_MAX 0 or > 63, et = 3, fmt = 3, a used buffer passing 2^32:
//             IN_ADDR + N_B * NCW, out_en: OUT_ADDR + OS * NCW, stat_en: STAT_ADDR + 8 * NCW
//             (N_B = input bytes per codeword of the format: 8 * ceil(N / K), K = 8 / 16 / 10 cells per beat for
//             fmt 0 / 1 / 2 (ip2_arch.md 2); OB = N / 8 or K / 8 (out_info), OS = OB rounded up to a
//             multiple of 8: the output stride, ip1_arch.md 8.3)
//   MISALIGN  IN_ADDR, OUT_ADDR (out_en), STAT_ADDR (stat_en) [2:0] != 0
// Both are set independently in v (visible v + 1); then no start, STATUS.busy = 0 from v + 1, no done,
// CYCLES = C_CHK. A legal descriptor gives start_o in v and busy_o = 1 from v + 1 up to and including the
// call_end_i cycle e. These checks make every engine command legal (aligned, length >= 1, no wrap past 2^32).
// "Idle" for a CTRL write: no check and no call, or the call_end_i cycle itself.
// CTRL write while idle: clears done_sticky (wins over call_end_i of the same cycle), except a start with an op
// other than 1 (BAD_OP in s, nothing else changes). CTRL write with start = 1 while busy (check or call, not the
// end cycle): START_BUSY, ignored (also BAD_OP if op != 1). CTRL write with start = 0 while busy: no effect.
// ERR: W1C; a set wins over a clear of the same bit in the same cycle. RD_RESP / WR_RESP / LLR_RANGE are set by
// their event inputs (one AXI read beat with RRESP[1], one B with BRESP[1], one accepted LLR beat with an
// out-of-range byte); LLR_RANGE also by an accepted LUT write of an out-of-range value, LUT_BUSY by an ignored LUT
// write.
// Counters: CYCLES (64 bit), RD_STALL, WR_STALL count the cycles s + 1 .. e (check and call; the stall counters
// only with their event), so CYCLES = e - s. RD_STALL and WR_STALL wrap at 2^32, CYCLES at 2^64. OPS counts call
// ends (visible e + 1, as done_sticky). Results at every cw_done_i (st_*_i of that codeword): LAST_ST0 / 1,
// SUM_ITERS (+= iters), NFAIL (+= !ok), MAX_ITERS (max), NCW_DONE (+1), NSUSP (+= ok && hchg >= HCHG_TH),
// SUM_HCHG (+= hchg, saturating).
// Reset: all registers 0 (LUT included) except ITER_MAX (20), FLAGS (0x0D), HCHG_TH (4096); ID, CONFIG, CODE_ID, CODE_HASH are
// constants. The latched op_* outputs and the check stage are datapath registers (loaded at s / s + 1, used
// only while the check or the call runs).
// Simulation-only checks (tag first): CSR_END call_end_i while no call runs, CSR_CW cw_done_i while no call runs.
module ldpc_dec_csr
  import ldpc_code_pkg::*;
#(
  parameter  int ADDR_W   = 12,                 // AXI4-Lite byte address width 9..32 (LUT window at 0x100)
  parameter  int FCLK_MHZ = 100,                // CONFIG only, 1..255
  parameter  int C_CHK    = 2,                  // descriptor check cycles s + 1 .. s + C_CHK, 2..15
  parameter  int P        = ldpc_code_pkg::Z,   // CONFIG only (lanes)
  parameter  int W_CH     = ldpc_pkg::W_CH,     // CONFIG and LUT entry width
  parameter  int W_M      = ldpc_pkg::W_M,      // CONFIG only
  parameter  int W_A      = ldpc_pkg::W_A,      // CONFIG only
  parameter  int NMS_NUM  = ldpc_pkg::NMS_NUM,  // CODE_ID only
  parameter  bit AUPD     = ldpc_pkg::AUPD,     // CONFIG only
  localparam int ITER_W   = ldpc_pkg::ITER_W,
  localparam int NUNSAT_W = ldpc_pkg::NUNSAT_W,
  localparam int HCHG_W   = ldpc_pkg::HCHG_W
) (
  input  logic                clk,
  input  logic                rst_n,
  // register access (axil_slave)
  input  logic                wr_en_i,
  input  logic [ADDR_W-1:0]   wr_addr_i,
  input  logic [31:0]         wr_data_i,
  input  logic                rd_en_i,
  input  logic [ADDR_W-1:0]   rd_addr_i,
  output logic [31:0]         rd_data_o,
  // call control
  output logic                start_o,          // legal call (verdict cycle v = s + C_CHK)
  output logic                busy_o,           // v + 1 .. e
  output logic                done_sticky_o,    // STATUS.done_sticky (irq level)
  input  logic                call_end_i,       // the call is complete (cycle e, only while busy_o)
  // latched descriptor (from s + 1)
  output logic [31:0]         op_in_addr_o,
  output logic [31:0]         op_out_addr_o,
  output logic [31:0]         op_stat_addr_o,
  output logic [15:0]         op_ncw_o,
  output logic [ITER_W-1:0]   op_iter_max_o,
  output logic [1:0]          op_et_o,
  output logic                op_out_en_o,
  output logic                op_stat_en_o,
  output logic                op_out_info_o,
  output logic [1:0]          op_fmt_o,         // input format (N4-11)
  output logic [31:0]         op_in_bytes_o,    // N_B(fmt) * NCW, valid from s + 2 (so at start_o)
  output logic [64*W_CH-1:0]  lut_o,            // LLR table, entry i = [i*W_CH +: W_CH] (N4-11)
  // events of the current cycle
  input  logic                cw_done_i,        // a codeword finished (core order) with its status:
  input  logic [ITER_W-1:0]   st_iters_i,
  input  logic                st_ok_i,
  input  logic [NUNSAT_W-1:0] st_nunsat_i,
  input  logic [HCHG_W-1:0]   st_hchg_i,
  input  logic                st_sat_i,
  input  logic                rd_resp_ev_i,     // read beat with RRESP[1]
  input  logic                wr_resp_ev_i,     // write response with BRESP[1]
  input  logic                llr_range_ev_i,   // LLR beat with an out-of-range byte
  input  logic                rd_stall_ev_i,
  input  logic                wr_stall_ev_i
);
  if (ADDR_W < 9 || ADDR_W > 32) $error("ldpc_dec_csr: ADDR_W=%0d must be 9..32", ADDR_W);
  if (FCLK_MHZ < 1 || FCLK_MHZ > 255) $error("ldpc_dec_csr: FCLK_MHZ=%0d must be 1..255", FCLK_MHZ);
  if (C_CHK < 2 || C_CHK > 15) $error("ldpc_dec_csr: C_CHK=%0d must be 2..15", C_CHK);
  if (P < 1 || P > Z || (P & (P - 1)) != 0) $error("ldpc_dec_csr: P=%0d must be a power of two <= Z=%0d", P, Z);
  if (NB > 255 || MB > 255 || NMS_NUM < 1 || NMS_NUM > 31)
    $error("ldpc_dec_csr: MB=%0d, NB=%0d, NMS_NUM=%0d do not fit CODE_ID", MB, NB, NMS_NUM);
  if (W_CH > 15 || W_M > 15 || W_A > 15) $error("ldpc_dec_csr: widths do not fit CONFIG");
  if (W_CH < 2 || W_CH > 8) $error("ldpc_dec_csr: W_CH=%0d must be 2..8 (LUT)", W_CH);
  if (N % 8 != 0) $error("ldpc_dec_csr: N=%0d must be a multiple of 8", N);

  // ---- constants
  localparam int          N_B0  = N;                         // input bytes per codeword, fmt 0 (int8 per variable)
  localparam int          N_B1  = (N + 15) / 16 * 8;         // fmt 1: 16 cells per beat
  localparam int          N_B2  = (N + 9) / 10 * 8;          // fmt 2: 10 cells per beat
  localparam int          OS_F  = (N / 8 + 7) / 8 * 8;       // output stride, full image (OB = N / 8)
  localparam int          OS_I  = (K / 8 + 7) / 8 * 8;       // output stride, information bits (OB = K / 8)
  localparam logic [31:0] ID_VAL     = 32'h4C44_0002;
  localparam logic [31:0] CONFIG_VAL = {2'b01, 1'b1, AUPD, 4'($clog2(P)), 4'(LZ), 4'(W_A), 4'(W_M), 4'(W_CH),
                                        8'(FCLK_MHZ)};
  localparam logic [31:0] CODE_ID_VAL = {11'd0, 5'(NMS_NUM), 8'(NB), 8'(MB)};
  localparam int          ERR_W = 8;
  localparam int          LCH   = (1 << (W_CH - 1)) - 1;       // largest LUT magnitude
  localparam int          CC_W  = $clog2(C_CHK + 1);

  // x * k for a constant k as a sum of shifted copies of x (no runtime multiplier, ip1_arch.md 9.1)
  function automatic logic [47:0] cmul(input logic [15:0] x, input int k);
    logic [47:0] s = '0;
    for (int i = 0; i < 31; i++)
      if (k[i]) s = s + (48'(x) << i);
    return s;
  endfunction

  // register word offsets (byte offset / 4)
  localparam logic [5:0] R_ID = 6'h00, R_CONFIG = 6'h01, R_CTRL = 6'h02, R_STATUS = 6'h03, R_ERR = 6'h04,
                         R_CYCLES = 6'h05, R_RDSTALL = 6'h06, R_WRSTALL = 6'h07, R_OPS = 6'h08, R_CODE_ID = 6'h09,
                         R_HASH = 6'h0A, R_CYC_HI = 6'h0B, R_IN = 6'h10, R_OUT = 6'h11, R_STAT = 6'h12,
                         R_NCW = 6'h13, R_ITMAX = 6'h14, R_FLAGS = 6'h15, R_HTH = 6'h16, R_LST0 = 6'h18,
                         R_LST1 = 6'h19, R_SUMIT = 6'h1A, R_NFAIL = 6'h1B, R_MAXIT = 6'h1C, R_NDONE = 6'h1D,
                         R_NSUSP = 6'h1E, R_SUMH = 6'h1F;
  localparam int E_START_BUSY = 0, E_BAD_OP = 1, E_BAD_DESC = 2, E_MISALIGN = 3, E_RD_RESP = 4, E_WR_RESP = 5,
                 E_LLR_RANGE = 6, E_LUT_BUSY = 7;

  // ---------------- decode ----------------
  logic        wr_hit, rd_hit, lut_wr, lut_rd;
  logic [5:0]  wr_w, rd_w;
  logic [31:0] wr_a32, rd_a32;
  assign wr_a32 = 32'(wr_addr_i);
  assign rd_a32 = 32'(rd_addr_i);
  assign wr_hit = wr_en_i && (wr_a32[31:8] == 24'd0);
  assign rd_hit = rd_a32[31:8] == 24'd0;
  assign lut_wr = wr_en_i && (wr_a32[31:8] == 24'd1);
  assign lut_rd = rd_a32[31:8] == 24'd1;
  assign wr_w   = wr_a32[7:2];
  assign rd_w   = rd_a32[7:2];

  // ---------------- descriptor registers ----------------
  logic [31:0] in_r, out_r, stat_r, ncw_r, itmax_r, hth_r;
  logic [6:0]  flags_r;

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      in_r    <= '0;
      out_r   <= '0;
      stat_r  <= '0;
      ncw_r   <= '0;
      itmax_r <= 32'(ldpc_pkg::ITER_MAX_DEF);
      flags_r <= 7'h0D;
      hth_r   <= 32'd4096;
    end else if (wr_hit) begin
      case (wr_w)
        R_IN:    in_r    <= wr_data_i;
        R_OUT:   out_r   <= wr_data_i;
        R_STAT:  stat_r  <= wr_data_i;
        R_NCW:   ncw_r   <= wr_data_i;
        R_ITMAX: itmax_r <= wr_data_i;
        R_FLAGS: flags_r <= wr_data_i[6:0];
        R_HTH:   hth_r   <= wr_data_i;
        default: ;
      endcase
    end

  // ---------------- CTRL and call state ----------------
  logic             busy_q, done_q, chk_q;
  logic [CC_W-1:0]  ccnt_q;
  logic             ctrl_wr, start_req, idle, op_ok, acc, stage, verdict, desc_ok, al_ok;
  logic [ERR_W-1:0] err_q, err_set;

  assign ctrl_wr   = wr_hit && (wr_w == R_CTRL);
  assign start_req = ctrl_wr && wr_data_i[0];
  assign idle      = (!chk_q && !busy_q) || call_end_i;
  assign op_ok     = wr_data_i[7:4] == 4'd1;
  assign acc       = start_req && idle && op_ok;           // accepted call: cycle s
  assign stage     = chk_q && ccnt_q == CC_W'(C_CHK);      // s + 1: products and end addresses
  assign verdict   = chk_q && ccnt_q == CC_W'(1);          // v = s + C_CHK
  assign start_o   = verdict && desc_ok && al_ok;
  assign busy_o    = busy_q;
  assign done_sticky_o = done_q;

  // ---------------- LLR table (N4-11, ip2_arch.md 3): saturating write while idle ----------------
  localparam logic signed [7:0] PCH = 8'(LCH);
  localparam logic signed [7:0] NCH = 8'(-LCH);
  logic [W_CH-1:0]   lut_q [64];
  logic signed [7:0] lut_x;
  logic [W_CH-1:0]   lut_w;
  logic              lut_oor;
  assign lut_x   = wr_data_i[7:0];
  assign lut_oor = (lut_x > PCH) || (lut_x < NCH);
  assign lut_w   = (lut_x > PCH) ? PCH[W_CH-1:0] : (lut_x < NCH) ? NCH[W_CH-1:0] : lut_x[W_CH-1:0];
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      for (int i = 0; i < 64; i++) lut_q[i] <= '0;
    end else if (lut_wr && idle) lut_q[wr_w] <= lut_w;
  for (genvar i = 0; i < 64; i++) begin : g_lut
    assign lut_o[i*W_CH +: W_CH] = lut_q[i];
  end

  // ---------------- latched descriptor (from s + 1) and check stage (from s + 2) ----------------
  logic [31:0] ncw_l, itmax_l, hth_l;
  logic [6:0]  flags_l;
  logic [32:0] in_end_q, out_end_q, stat_end_q;
  logic        rng_ok_q;

  logic [47:0] in_prod;
  always_comb
    case (flags_l[6:5])
      2'd1:    in_prod = cmul(ncw_l[15:0], N_B1);
      2'd2:    in_prod = cmul(ncw_l[15:0], N_B2);
      default: in_prod = cmul(ncw_l[15:0], N_B0);
    endcase

  always_ff @(posedge clk) begin
    if (acc) begin
      op_in_addr_o   <= in_r;
      op_out_addr_o  <= out_r;
      op_stat_addr_o <= stat_r;
      ncw_l          <= ncw_r;
      itmax_l        <= itmax_r;
      flags_l        <= flags_r;
      hth_l          <= hth_r;
    end
    if (stage) begin
      in_end_q   <= {1'b0, op_in_addr_o} + 33'(in_prod);
      out_end_q  <= {1'b0, op_out_addr_o} + 33'(flags_l[4] ? cmul(ncw_l[15:0], OS_I) : cmul(ncw_l[15:0], OS_F));
      stat_end_q <= {1'b0, op_stat_addr_o} + {14'd0, ncw_l[15:0], 3'b000};
      rng_ok_q   <= (ncw_l != 32'd0) && (ncw_l <= 32'd65535) && (itmax_l != 32'd0) && (itmax_l <= 32'd63) &&
                    (flags_l[1:0] != 2'd3) && (flags_l[6:5] != 2'd3);
      op_in_bytes_o <= 32'(in_prod);
    end
  end
  assign op_ncw_o      = ncw_l[15:0];
  assign op_iter_max_o = itmax_l[ITER_W-1:0];
  assign op_et_o       = flags_l[1:0];
  assign op_out_en_o   = flags_l[2];
  assign op_stat_en_o  = flags_l[3];
  assign op_out_info_o = flags_l[4];
  assign op_fmt_o      = flags_l[6:5];

  // verdict (v): end address <= 2^32
  function automatic logic fits(input logic [32:0] e);
    return !e[32] || e[31:0] == 32'd0;
  endfunction
  assign desc_ok = rng_ok_q && fits(in_end_q) && (!flags_l[2] || fits(out_end_q)) &&
                   (!flags_l[3] || fits(stat_end_q));
  assign al_ok   = (op_in_addr_o[2:0] == 3'd0) && (!flags_l[2] || op_out_addr_o[2:0] == 3'd0) &&
                   (!flags_l[3] || op_stat_addr_o[2:0] == 3'd0);

  always_comb begin
    err_set               = '0;
    err_set[E_START_BUSY] = start_req && !idle;
    err_set[E_BAD_OP]     = start_req && !op_ok;
    err_set[E_BAD_DESC]   = verdict && !desc_ok;
    err_set[E_MISALIGN]   = verdict && !al_ok;
    err_set[E_RD_RESP]    = rd_resp_ev_i;
    err_set[E_WR_RESP]    = wr_resp_ev_i;
    err_set[E_LLR_RANGE]  = llr_range_ev_i || (lut_wr && idle && lut_oor);
    err_set[E_LUT_BUSY]   = lut_wr && !idle;
  end

  // ---------------- state, ERR, counters, results ----------------
  logic [63:0]         cyc_q;
  logic [31:0]         rdst_q, wrst_q, ops_q, sumit_q, nfail_q, ndone_q, nsusp_q, sumh_q;
  logic [ITER_W-1:0]   maxit_q;
  logic [31:0]         lst0_q, lst1_q;
  logic [32:0]         sumh_n;
  assign sumh_n = {1'b0, sumh_q} + 33'(st_hchg_i);

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      busy_q  <= 1'b0;
      chk_q   <= 1'b0;
      ccnt_q  <= '0;
      done_q  <= 1'b0;
      err_q   <= '0;
      cyc_q   <= '0;
      rdst_q  <= '0;
      wrst_q  <= '0;
      ops_q   <= '0;
      lst0_q  <= '0;
      lst1_q  <= '0;
      sumit_q <= '0;
      nfail_q <= '0;
      maxit_q <= '0;
      ndone_q <= '0;
      nsusp_q <= '0;
      sumh_q  <= '0;
    end else begin
      if (acc) begin
        chk_q  <= 1'b1;
        ccnt_q <= CC_W'(C_CHK);
      end else if (chk_q) begin
        ccnt_q <= ccnt_q - 1'b1;
        if (verdict) chk_q <= 1'b0;
      end
      if (start_o) busy_q <= 1'b1;
      else if (call_end_i) busy_q <= 1'b0;
      // done_sticky: a CTRL write while idle clears it (wins over call_end_i), except a start with an illegal op
      if (ctrl_wr && idle && !(wr_data_i[0] && !op_ok)) done_q <= 1'b0;
      else if (call_end_i) done_q <= 1'b1;
      // ERR: W1C, set wins
      err_q <= (err_q & ~((wr_hit && wr_w == R_ERR) ? wr_data_i[ERR_W-1:0] : '0)) | err_set;
      if (acc) begin
        cyc_q  <= '0;
        rdst_q <= '0;
        wrst_q <= '0;
      end else if (chk_q || busy_q) begin
        cyc_q <= cyc_q + 64'd1;
        if (rd_stall_ev_i) rdst_q <= rdst_q + 32'd1;
        if (wr_stall_ev_i) wrst_q <= wrst_q + 32'd1;
      end
      if (call_end_i) ops_q <= ops_q + 32'd1;
      if (acc) begin
        lst0_q  <= '0;
        lst1_q  <= '0;
        sumit_q <= '0;
        nfail_q <= '0;
        maxit_q <= '0;
        ndone_q <= '0;
        nsusp_q <= '0;
        sumh_q  <= '0;
      end else if (cw_done_i) begin
        lst0_q  <= {5'd0, 11'(st_nunsat_i), 8'd0, st_sat_i, st_ok_i, 6'(st_iters_i)};
        lst1_q  <= {8'd0, 24'(st_hchg_i)};
        sumit_q <= sumit_q + 32'(st_iters_i);
        nfail_q <= nfail_q + 32'(!st_ok_i);
        if (st_iters_i > maxit_q) maxit_q <= st_iters_i;
        ndone_q <= ndone_q + 32'd1;
        nsusp_q <= nsusp_q + 32'(st_ok_i && 32'(st_hchg_i) >= hth_l);
        sumh_q  <= sumh_n[32] ? 32'hFFFF_FFFF : sumh_n[31:0];
      end
    end

  // ---------------- read mux (state before the write of the same cycle) ----------------
  always_comb begin
    rd_data_o = 32'd0;
    if (rd_hit)
      case (rd_w)
        R_ID:      rd_data_o = ID_VAL;
        R_CONFIG:  rd_data_o = CONFIG_VAL;
        R_STATUS:  rd_data_o = {29'd0, err_q != '0, done_q, chk_q || busy_q};
        R_ERR:     rd_data_o = 32'(err_q);
        R_CYCLES:  rd_data_o = cyc_q[31:0];
        R_RDSTALL: rd_data_o = rdst_q;
        R_WRSTALL: rd_data_o = wrst_q;
        R_OPS:     rd_data_o = ops_q;
        R_CODE_ID: rd_data_o = CODE_ID_VAL;
        R_HASH:    rd_data_o = CODE_HASH;
        R_CYC_HI:  rd_data_o = cyc_q[63:32];
        R_IN:      rd_data_o = in_r;
        R_OUT:     rd_data_o = out_r;
        R_STAT:    rd_data_o = stat_r;
        R_NCW:     rd_data_o = ncw_r;
        R_ITMAX:   rd_data_o = itmax_r;
        R_FLAGS:   rd_data_o = {25'd0, flags_r};
        R_HTH:     rd_data_o = hth_r;
        R_LST0:    rd_data_o = lst0_q;
        R_LST1:    rd_data_o = lst1_q;
        R_SUMIT:   rd_data_o = sumit_q;
        R_NFAIL:   rd_data_o = nfail_q;
        R_MAXIT:   rd_data_o = 32'(maxit_q);
        R_NDONE:   rd_data_o = ndone_q;
        R_NSUSP:   rd_data_o = nsusp_q;
        R_SUMH:    rd_data_o = sumh_q;
        default:   rd_data_o = 32'd0;
      endcase
    else if (lut_rd)
      rd_data_o = 32'(signed'(lut_q[rd_w]));
  end

  logic unused_rd_en;
  assign unused_rd_en = rd_en_i;  // reads have no side effects

`ifndef SYNTHESIS
  always @(posedge clk)
    if (rst_n === 1'b1) begin
      if (call_end_i === 1'b1 && busy_q !== 1'b1)
        $error("CSR_END ldpc_dec_csr %m: call_end_i while no call runs");
      if (cw_done_i === 1'b1 && busy_q !== 1'b1)
        $error("CSR_CW ldpc_dec_csr %m: cw_done_i while no call runs");
    end
`endif

endmodule
