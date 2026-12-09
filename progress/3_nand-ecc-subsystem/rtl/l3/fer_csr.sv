// fer_csr: register file of the FER loop top fer_top (L3), docs/spec/fer_arch.md 10 (register map 10.1, rules 10.2).
// Same frame as ldpc_dec_csr / ldpc_enc_csr (ip1_arch.md 8.1, 8.6; ip3_arch.md 6): done_sticky, W1C with set winning,
// undefined addresses read 0 and ignore writes, WSTRB ignored, address bits [1:0] ignored, reserved bits read 0. The
// LUT window is the IP1 one (ip2_arch.md 3: int8 write saturated to W_CH, LLR_RANGE, sign-extended read, busy write
// ignored); the channel table window TAB[s][j] (ip5_arch.md 5) is write-only.
//
// Input: the register access interface of axil_slave (one write and one read strobe per cycle). Every register action
// happens in the cycle of the strobe; a read in the same cycle as a write returns the state before that write.
//
//   0x000 ID         R      0x4645_0001 ("FE", version 1)
//   0x004 CONFIG     R      [7:0] FCLK_MHZ, [11:8] W_CH, [15:12] G, [23:20] log2 Z
//   0x008 CTRL       W      bit0 start, bit1 stop; reads 0
//   0x00C STATUS     R      bit0 busy (busy_i || done_i), bit1 done_sticky, bit2 err_any (ERR != 0)
//   0x010 ERR        R/W1C  bit0 START_BUSY, bit1 BAD_CFG, bit2 CFG_BUSY, bit3 TAB_BUSY, bit4 LUT_BUSY, bit5 LLR_RANGE
//   0x014 RUNS       R      completed runs (done_i pulses)
//   0x024 CODE_ID    R      [7:0] MB, [15:8] NB
//   0x028 CODE_HASH  R      ldpc_code_pkg::CODE_HASH (same value as IP1 / IP3)
//   0x040 SEED_LO    RW     cfg_seed_o[31:0]
//   0x044 SEED_HI    RW     cfg_seed_o[63:32]
//   0x048 F0_LO      RW     cfg_f0_o[31:0]   (first stream)
//   0x04C F0_HI      RW     cfg_f0_o[63:32]
//   0x050 NFR        RW     frames of a run
//   0x054 MAX_FE     RW     frame error limit (0: none)
//   0x058 ITER_MAX   RW     32 bits as written (reset 20); legal 1..63, cfg_iter_max_o = [5:0]
//   0x05C FLAGS      RW     [1:0] et (reset 1: ET-A; 3 is illegal), [2] zero_cw; [31:3] not stored, read 0
//   0x060 CH_CFG     RW     [5:0] npt, [9:8] other bits (ob); other bits not stored, read 0
//   0x064 SOF        RW     [23:0] state_of table; [31:24] not stored, read 0
//   0x080 FRAMES     R      cnt_frames_i
//   0x084 FE         R      cnt_fe_i
//   0x088 FE_INFO    R      cnt_fe_info_i
//   0x08C UNDET      R      cnt_undet_i
//   0x090 OK         R      cnt_ok_i
//   0x094 ITMAX_OK   R      [5:0] cnt_itmax_ok_i
//   0x098 RANGE      R      cnt_range_i
//   0x0A0 BE_LO      R      cnt_be_i[31:0];    the read latches cnt_be_i[47:32] into the BE_HI shadow
//   0x0A4 BE_HI      R      shadow [15:0] (value of the last BE_LO read; 0 after reset)
//   0x0A8 ITERS_LO   R      cnt_iters_i[31:0]; latches cnt_iters_i[39:32] into the ITERS_HI shadow
//   0x0AC ITERS_HI   R      shadow [7:0]
//   0x0B0 CYC_LO     R      cyc_i[31:0];       latches cyc_i[47:32] into the CYC_HI shadow
//   0x0B4 CYC_HI     R      shadow [15:0]
//   0x100 + 4 i      RW     LUT[i], i = 0..63: write [7:0] as int8 x, store sat(x, 2^(W_CH-1) - 1) (golden g_llr_sat;
//                           -2^(W_CH-1) is out of range too), out of range sets LLR_RANGE; read sign-extended
//   0x800 + 4 (64 s + j)    TAB[s][j], s = 0..7, j = 0..62: write-only, tw_* to the channel emulator table; j = 63 is
//                           not an entry (undefined address); reads 0
//   other                   read 0, write ignored
//
// Rules (fer_arch.md 10.2). "Busy" = busy_i (fer_loop busy_o, cycles s + 1 .. e of a run started in cycle s).
// - CTRL write with start = 1 in cycle s while not busy: if ITER_MAX is 1..63 and et != 3, start_o = 1 in s (fer_loop
//   samples the cfg_* outputs and starts; busy_i = 1 from s + 1); else BAD_CFG and nothing starts. While busy:
//   START_BUSY, ignored. CTRL write with stop = 1 while busy: stop_o = 1 in that cycle (fer_loop finishes the frames
//   already started and counts them); while not busy stop is ignored (no error).
// - done_sticky: set by done_i (fer_loop done_o, the cycle after the run's last busy cycle); cleared by any CTRL write
//   while not busy. In the done_i cycle the set wins, except over an accepted start (start_o) of that cycle, which
//   clears it for the new run: a stop (or CTRL = 0) write that lands exactly in the done cycle cannot lose the done
//   event (irq would never rise). irq = done_sticky (fer_top). STATUS.busy includes the done_i cycle, so a STATUS read
//   with busy = 0 after a start always shows done_sticky = 1 (unless a later CTRL write cleared it).
// - Configuration registers (0x040..0x064), LUT and TAB writes while busy are ignored and set CFG_BUSY / LUT_BUSY /
//   TAB_BUSY. So every cfg_* output, lut_o and the channel table are constant for the whole run (fer_loop FL_CFG,
//   FL_TWBUSY never fire). An out-of-range LUT write while busy sets LUT_BUSY only.
// - ERR: W1C; a set wins over a clear of the same bit in the same cycle.
// - Counters are fer_loop's (cleared by fer_loop at start, final from done_i). Every 32-bit read is a single sample.
//   A value wider than 32 bits is read as the pair X_LO, X_HI: the X_LO read takes the whole value in its strobe
//   cycle and keeps the high part in a shadow register that X_HI returns, so LO then HI is consistent while the counter
//   runs. Registers read one after the other during a run are samples of different cycles; after done_sticky they are
//   all final. RUNS counts done_i.
// Reset: all registers 0 except ITER_MAX (20) and FLAGS (et 1); ID, CONFIG, CODE_ID, CODE_HASH are constants.
// Simulation-only check (tag first): FC_DONE done_i while busy_i.
module fer_csr
  import ldpc_code_pkg::*;
#(
  parameter  int ADDR_W   = 12,                 // AXI4-Lite byte address width 12..32 (TAB window at 0x800)
  parameter  int FCLK_MHZ = 100,                // CONFIG only, 1..255
  parameter  int G        = 10,                 // CONFIG only (chan_emu lanes), 1..15
  parameter  int W_CH     = ldpc_pkg::W_CH      // LUT entry width 2..8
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
  // run control (fer_loop)
  output logic                start_o,          // pulse in the CTRL write cycle s
  output logic                stop_o,           // pulse, only while busy_i
  input  logic                busy_i,
  input  logic                done_i,
  output logic                done_sticky_o,    // STATUS.done_sticky (irq level)
  // configuration (static while busy_i)
  output logic [63:0]         cfg_seed_o,
  output logic [63:0]         cfg_f0_o,
  output logic [31:0]         cfg_nfr_o,
  output logic [31:0]         cfg_max_fe_o,
  output logic                cfg_zero_o,
  output logic [5:0]          cfg_iter_max_o,
  output logic [1:0]          cfg_et_o,
  output logic [5:0]          cfg_npt_o,
  output logic [1:0]          cfg_ob_o,
  output logic [23:0]         cfg_sof_o,
  output logic [64*W_CH-1:0]  lut_o,            // LLR table, entry i = [i*W_CH +: W_CH]
  // channel table write (only while not busy_i)
  output logic                tw_en_o,
  output logic [2:0]          tw_s_o,
  output logic [5:0]          tw_j_o,
  output logic [31:0]         tw_d_o,
  // counters (fer_loop)
  input  logic [31:0]         cnt_frames_i,
  input  logic [31:0]         cnt_fe_i,
  input  logic [31:0]         cnt_fe_info_i,
  input  logic [31:0]         cnt_undet_i,
  input  logic [31:0]         cnt_ok_i,
  input  logic [47:0]         cnt_be_i,
  input  logic [39:0]         cnt_iters_i,
  input  logic [5:0]          cnt_itmax_ok_i,
  input  logic [31:0]         cnt_range_i,
  input  logic [47:0]         cyc_i
);
  if (ADDR_W < 12 || ADDR_W > 32) $error("fer_csr: ADDR_W=%0d must be 12..32", ADDR_W);
  if (FCLK_MHZ < 1 || FCLK_MHZ > 255) $error("fer_csr: FCLK_MHZ=%0d must be 1..255", FCLK_MHZ);
  if (G < 1 || G > 15) $error("fer_csr: G=%0d must be 1..15", G);
  if (W_CH < 2 || W_CH > 8) $error("fer_csr: W_CH=%0d must be 2..8 (LUT)", W_CH);
  if (NB > 255 || MB > 255) $error("fer_csr: MB=%0d, NB=%0d do not fit CODE_ID", MB, NB);

  // ---- constants
  localparam logic [31:0] ID_VAL      = 32'h4645_0001;
  localparam logic [31:0] CONFIG_VAL  = {8'd0, 4'(LZ), 4'd0, 4'(G), 4'(W_CH), 8'(FCLK_MHZ)};
  localparam logic [31:0] CODE_ID_VAL = {16'd0, 8'(NB), 8'(MB)};
  localparam int          ERR_W = 6;
  localparam int          LCH   = (1 << (W_CH - 1)) - 1;       // largest LUT magnitude
  localparam logic signed [7:0] PCH = 8'(LCH), NCH = 8'(-LCH);

  // register word offsets (byte offset / 4) in the first 256 bytes
  localparam logic [5:0] R_ID = 6'h00, R_CONFIG = 6'h01, R_CTRL = 6'h02, R_STATUS = 6'h03, R_ERR = 6'h04,
                         R_RUNS = 6'h05, R_CODE_ID = 6'h09, R_HASH = 6'h0A,
                         R_SEEDL = 6'h10, R_SEEDH = 6'h11, R_F0L = 6'h12, R_F0H = 6'h13, R_NFR = 6'h14,
                         R_MFE = 6'h15, R_ITMAX = 6'h16, R_FLAGS = 6'h17, R_CHCFG = 6'h18, R_SOF = 6'h19,
                         R_FRAMES = 6'h20, R_FE = 6'h21, R_FEI = 6'h22, R_UNDET = 6'h23, R_OK = 6'h24,
                         R_ITMOK = 6'h25, R_RANGE = 6'h26, R_BEL = 6'h28, R_BEH = 6'h29, R_ITL = 6'h2A,
                         R_ITH = 6'h2B, R_CYL = 6'h2C, R_CYH = 6'h2D;
  localparam int E_START_BUSY = 0, E_BAD_CFG = 1, E_CFG_BUSY = 2, E_TAB_BUSY = 3, E_LUT_BUSY = 4, E_LLR_RANGE = 5;

  // ---------------- decode ----------------
  logic        wr_hit, rd_hit, lut_wr, lut_rd, tab_wr, cfg_wr;
  logic [5:0]  wr_w, rd_w;
  logic [31:0] wr_a32, rd_a32;
  assign wr_a32 = 32'(wr_addr_i);
  assign rd_a32 = 32'(rd_addr_i);
  assign wr_hit = wr_en_i && (wr_a32[31:8] == 24'd0);
  assign rd_hit = rd_a32[31:8] == 24'd0;
  assign lut_wr = wr_en_i && (wr_a32[31:8] == 24'd1);
  assign lut_rd = rd_a32[31:8] == 24'd1;
  assign tab_wr = wr_en_i && (wr_a32[31:11] == 21'd1) && (wr_a32[7:2] != 6'd63);
  assign cfg_wr = wr_hit && (wr_w >= R_SEEDL) && (wr_w <= R_SOF);
  assign wr_w   = wr_a32[7:2];
  assign rd_w   = rd_a32[7:2];

  // ---------------- configuration registers (written only while not busy) ----------------
  logic [31:0] seedl_r, seedh_r, f0l_r, f0h_r, nfr_r, mfe_r, itmax_r;
  logic [2:0]  flags_r;
  logic [5:0]  npt_r;
  logic [1:0]  ob_r;
  logic [23:0] sof_r;

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      seedl_r <= '0;
      seedh_r <= '0;
      f0l_r   <= '0;
      f0h_r   <= '0;
      nfr_r   <= '0;
      mfe_r   <= '0;
      itmax_r <= 32'd20;
      flags_r <= 3'b001;
      npt_r   <= '0;
      ob_r    <= '0;
      sof_r   <= '0;
    end else if (cfg_wr && !busy_i) begin
      case (wr_w)
        R_SEEDL: seedl_r <= wr_data_i;
        R_SEEDH: seedh_r <= wr_data_i;
        R_F0L:   f0l_r   <= wr_data_i;
        R_F0H:   f0h_r   <= wr_data_i;
        R_NFR:   nfr_r   <= wr_data_i;
        R_MFE:   mfe_r   <= wr_data_i;
        R_ITMAX: itmax_r <= wr_data_i;
        R_FLAGS: flags_r <= wr_data_i[2:0];
        R_CHCFG: begin npt_r <= wr_data_i[5:0]; ob_r <= wr_data_i[9:8]; end
        R_SOF:   sof_r   <= wr_data_i[23:0];
        default: ;
      endcase
    end

  assign cfg_seed_o     = {seedh_r, seedl_r};
  assign cfg_f0_o       = {f0h_r, f0l_r};
  assign cfg_nfr_o      = nfr_r;
  assign cfg_max_fe_o   = mfe_r;
  assign cfg_zero_o     = flags_r[2];
  assign cfg_iter_max_o = itmax_r[5:0];
  assign cfg_et_o       = flags_r[1:0];
  assign cfg_npt_o      = npt_r;
  assign cfg_ob_o       = ob_r;
  assign cfg_sof_o      = sof_r;

  // ---------------- LLR table (ip2_arch.md 3): saturating write while not busy ----------------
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
    end else if (lut_wr && !busy_i) lut_q[wr_w] <= lut_w;
  for (genvar i = 0; i < 64; i++) begin : g_lut
    assign lut_o[i*W_CH +: W_CH] = lut_q[i];
  end

  // ---------------- channel table write port ----------------
  assign tw_en_o = tab_wr && !busy_i;
  assign tw_s_o  = wr_a32[10:8];
  assign tw_j_o  = wr_a32[7:2];
  assign tw_d_o  = wr_data_i;

  // ---------------- CTRL, run state, ERR ----------------
  logic             ctrl_wr, start_req, cfg_ok, done_q;
  logic [ERR_W-1:0] err_q, err_set;
  logic [31:0]      runs_q;
  assign ctrl_wr   = wr_hit && (wr_w == R_CTRL);
  assign start_req = ctrl_wr && wr_data_i[0];
  assign cfg_ok    = (itmax_r != 32'd0) && (itmax_r <= 32'd63) && (flags_r[1:0] != 2'd3);
  assign start_o   = start_req && !busy_i && cfg_ok;
  assign stop_o    = ctrl_wr && wr_data_i[1] && busy_i;
  assign done_sticky_o = done_q;

  always_comb begin
    err_set               = '0;
    err_set[E_START_BUSY] = start_req && busy_i;
    err_set[E_BAD_CFG]    = start_req && !busy_i && !cfg_ok;
    err_set[E_CFG_BUSY]   = cfg_wr && busy_i;
    err_set[E_TAB_BUSY]   = tab_wr && busy_i;
    err_set[E_LUT_BUSY]   = lut_wr && busy_i;
    err_set[E_LLR_RANGE]  = lut_wr && !busy_i && lut_oor;
  end

  // ---------------- high-part shadows of the 64-bit pairs ----------------
  logic [15:0] beh_q, cyh_q;
  logic [7:0]  ith_q;

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      done_q <= 1'b0;
      err_q  <= '0;
      runs_q <= '0;
      beh_q  <= '0;
      ith_q  <= '0;
      cyh_q  <= '0;
    end else begin
      if (done_i && !start_o) done_q <= 1'b1;
      else if (ctrl_wr && !busy_i) done_q <= 1'b0;
      err_q <= (err_q & ~((wr_hit && wr_w == R_ERR) ? wr_data_i[ERR_W-1:0] : '0)) | err_set;
      if (done_i) runs_q <= runs_q + 32'd1;
      if (rd_en_i && rd_hit) begin
        if (rd_w == R_BEL) beh_q <= cnt_be_i[47:32];
        if (rd_w == R_ITL) ith_q <= cnt_iters_i[39:32];
        if (rd_w == R_CYL) cyh_q <= cyc_i[47:32];
      end
    end

  // ---------------- read mux (state before the write of the same cycle) ----------------
  always_comb begin
    rd_data_o = 32'd0;
    if (rd_hit)
      case (rd_w)
        R_ID:      rd_data_o = ID_VAL;
        R_CONFIG:  rd_data_o = CONFIG_VAL;
        R_STATUS:  rd_data_o = {29'd0, err_q != '0, done_q, busy_i || done_i};
        R_ERR:     rd_data_o = 32'(err_q);
        R_RUNS:    rd_data_o = runs_q;
        R_CODE_ID: rd_data_o = CODE_ID_VAL;
        R_HASH:    rd_data_o = CODE_HASH;
        R_SEEDL:   rd_data_o = seedl_r;
        R_SEEDH:   rd_data_o = seedh_r;
        R_F0L:     rd_data_o = f0l_r;
        R_F0H:     rd_data_o = f0h_r;
        R_NFR:     rd_data_o = nfr_r;
        R_MFE:     rd_data_o = mfe_r;
        R_ITMAX:   rd_data_o = itmax_r;
        R_FLAGS:   rd_data_o = {29'd0, flags_r};
        R_CHCFG:   rd_data_o = {22'd0, ob_r, 2'd0, npt_r};
        R_SOF:     rd_data_o = {8'd0, sof_r};
        R_FRAMES:  rd_data_o = cnt_frames_i;
        R_FE:      rd_data_o = cnt_fe_i;
        R_FEI:     rd_data_o = cnt_fe_info_i;
        R_UNDET:   rd_data_o = cnt_undet_i;
        R_OK:      rd_data_o = cnt_ok_i;
        R_ITMOK:   rd_data_o = {26'd0, cnt_itmax_ok_i};
        R_RANGE:   rd_data_o = cnt_range_i;
        R_BEL:     rd_data_o = cnt_be_i[31:0];
        R_BEH:     rd_data_o = {16'd0, beh_q};
        R_ITL:     rd_data_o = cnt_iters_i[31:0];
        R_ITH:     rd_data_o = {24'd0, ith_q};
        R_CYL:     rd_data_o = cyc_i[31:0];
        R_CYH:     rd_data_o = {16'd0, cyh_q};
        default:   rd_data_o = 32'd0;
      endcase
    else if (lut_rd)
      rd_data_o = 32'(signed'(lut_q[rd_w]));
  end

`ifndef SYNTHESIS
  always @(posedge clk)
    if (rst_n === 1'b1 && done_i === 1'b1 && busy_i !== 1'b0)
      $error("FC_DONE fer_csr %m: done_i while busy_i");
`endif

endmodule
