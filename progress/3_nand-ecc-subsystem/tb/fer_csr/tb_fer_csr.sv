// tb_fer_csr: fer_csr (rtl/l3/fer_csr.sv, N4-14) alone against a register-file model written from docs/spec/fer_arch.md
// 10.1 (register map) and 10.2 (rules). Same method as tb_ldpc_enc_csr / tb_ldpc_dec_csr.
//
// The loop side is a TB model of fer_loop's handshake: start_o in cycle s -> busy_i = 1 from s + 1 for a random number
// of cycles (shortened after stop_o), then busy_i = 0 and done_i = 1 for one cycle (fer_loop: done_o in the cycle after
// the last busy cycle). Counter inputs (cnt_*_i, cyc_i) take random full-width values at random cycles, also between a
// LO read and the HI read of a pair.
// Register strobes:
//   +AXI=0  the TB drives the strobe interface directly, a random write and a random read every cycle (+PWR percent
//           writes), so every rule is hit at every relative timing (write in the run's first / last busy cycle, CTRL in
//           the done cycle, W1C against a set, ...).
//   +AXI=1  the strobes come from axil_slave driven by the AXI4-Lite master BFM (tb/common/axil_bfm) with random
//           VALID / READY delays (bfm.maxd 0..+MAXD per transaction) and random transactions; every read returned by
//           the BFM must equal the model's value in the read strobe cycle.
// Checks at every negedge (the DUT samples at posedge, so the model is advanced after the compare): rd_data_o for the
// presented read address, start_o, stop_o, done_sticky_o, every cfg_* output, lut_o, tw_en_o and (when 1) tw_s / j / d.
// Address draws: every register, unaligned byte addresses, undefined addresses of the register window, the LUT window,
// the TAB window (j = 63 included), undefined addresses above the LUT window. Values: ITER_MAX 0 / 1 / 63 / 64 / 2^32 - 1
// / random, FLAGS with et 3, LUT int8 in and out of range, ERR all ones / random, CTRL start / stop combinations.
// Coverage (each must happen): listed in req[] below. Every ERR source is a write, so a W1C and a set of the same
// bit never fall in one cycle (one write strobe per cycle). +SEED +N_CYC +PWR +PCTRL +RUNMAX +AXI +MAXD.
`timescale 1ns / 1ps
module tb_fer_csr #(
  parameter int G    = 10,
  parameter int W_CH = ldpc_pkg::W_CH
);
  import tb_util_pkg::*;
  import ldpc_code_pkg::MB, ldpc_code_pkg::NB, ldpc_code_pkg::LZ, ldpc_code_pkg::CODE_HASH, ldpc_code_pkg::CODE_NAME;

  localparam int ADDR_W = 12, LCH = (1 << (W_CH - 1)) - 1;
  localparam int A_ID = 'h00, A_CONFIG = 'h04, A_CTRL = 'h08, A_STATUS = 'h0C, A_ERR = 'h10, A_RUNS = 'h14,
                 A_CODEID = 'h24, A_HASH = 'h28, A_SEEDL = 'h40, A_SEEDH = 'h44, A_F0L = 'h48, A_F0H = 'h4C,
                 A_NFR = 'h50, A_MFE = 'h54, A_ITMAX = 'h58, A_FLAGS = 'h5C, A_CHCFG = 'h60, A_SOF = 'h64,
                 A_FRAMES = 'h80, A_FE = 'h84, A_FEI = 'h88, A_UNDET = 'h8C, A_OK = 'h90, A_ITMOK = 'h94,
                 A_RANGE = 'h98, A_BEL = 'hA0, A_BEH = 'hA4, A_ITL = 'hA8, A_ITH = 'hAC, A_CYL = 'hB0, A_CYH = 'hB4,
                 A_LUT = 'h100, A_TAB = 'h800;
  int regs[] = '{A_ID, A_CONFIG, A_CTRL, A_STATUS, A_ERR, A_RUNS, A_CODEID, A_HASH, A_SEEDL, A_SEEDH, A_F0L, A_F0H,
                 A_NFR, A_MFE, A_ITMAX, A_FLAGS, A_CHCFG, A_SOF, A_FRAMES, A_FE, A_FEI, A_UNDET, A_OK, A_ITMOK,
                 A_RANGE, A_BEL, A_BEH, A_ITL, A_ITH, A_CYL, A_CYH};
  int cfgs[] = '{A_SEEDL, A_SEEDH, A_F0L, A_F0H, A_NFR, A_MFE, A_ITMAX, A_FLAGS, A_CHCFG, A_SOF};

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  // ---- strobes: direct (AXI = 0) or from axil_slave (AXI = 1)
  logic              d_wr_en = 0, d_rd_en = 0;
  logic [ADDR_W-1:0] d_wr_addr = 0, d_rd_addr = 0;
  logic [31:0]       d_wr_data = 0;
  logic              s_wr_en, s_rd_en;
  logic [ADDR_W-1:0] s_wr_addr, s_rd_addr;
  logic [31:0]       s_wr_data;
  logic              wr_en, rd_en;
  logic [ADDR_W-1:0] wr_addr, rd_addr;
  logic [31:0]       wr_data, rd_data;
  bit                via_axi = 0;
  assign wr_en   = via_axi ? s_wr_en : d_wr_en;
  assign wr_addr = via_axi ? s_wr_addr : d_wr_addr;
  assign wr_data = via_axi ? s_wr_data : d_wr_data;
  assign rd_en   = via_axi ? s_rd_en : d_rd_en;
  assign rd_addr = via_axi ? s_rd_addr : d_rd_addr;

  // ---- loop side
  logic        busy_i = 0, done_i = 0;
  logic [31:0] c_fr = 0, c_fe = 0, c_fei = 0, c_ud = 0, c_ok = 0, c_rg = 0;
  logic [47:0] c_be = 0, c_cyc = 0;
  logic [39:0] c_it = 0;
  logic [5:0]  c_itm = 0;
  // ---- DUT outputs
  logic               start_o, stop_o, dst_o, zero_o, tw_en_o;
  logic [63:0]        seed_o, f0_o;
  logic [31:0]        nfr_o, mfe_o, tw_d_o;
  logic [5:0]         itmax_o, npt_o, tw_j_o;
  logic [1:0]         et_o, ob_o;
  logic [23:0]        sof_o;
  logic [2:0]         tw_s_o;
  logic [64*W_CH-1:0] lut_o;

  fer_csr #(.ADDR_W(ADDR_W), .FCLK_MHZ(100), .G(G), .W_CH(W_CH)) dut (
    .clk, .rst_n,
    .wr_en_i (wr_en), .wr_addr_i (wr_addr), .wr_data_i (wr_data),
    .rd_en_i (rd_en), .rd_addr_i (rd_addr), .rd_data_o (rd_data),
    .start_o, .stop_o, .busy_i, .done_i, .done_sticky_o (dst_o),
    .cfg_seed_o (seed_o), .cfg_f0_o (f0_o), .cfg_nfr_o (nfr_o), .cfg_max_fe_o (mfe_o), .cfg_zero_o (zero_o),
    .cfg_iter_max_o (itmax_o), .cfg_et_o (et_o), .cfg_npt_o (npt_o), .cfg_ob_o (ob_o), .cfg_sof_o (sof_o),
    .lut_o, .tw_en_o, .tw_s_o, .tw_j_o, .tw_d_o,
    .cnt_frames_i (c_fr), .cnt_fe_i (c_fe), .cnt_fe_info_i (c_fei), .cnt_undet_i (c_ud), .cnt_ok_i (c_ok),
    .cnt_be_i (c_be), .cnt_iters_i (c_it), .cnt_itmax_ok_i (c_itm), .cnt_range_i (c_rg), .cyc_i (c_cyc));

  logic [ADDR_W-1:0] awaddr, araddr;
  logic [2:0]        awprot, arprot;
  logic              awvalid, awready, wvalid, wready, bvalid, bready, arvalid, arready, rvalid, rready;
  logic [31:0]       wdata, rdata;
  logic [3:0]        wstrb;
  logic [1:0]        bresp, rresp;
  axil_slave #(.ADDR_W(ADDR_W), .DATA_W(32)) u_axil (
    .clk, .rst_n,
    .s_axi_awaddr_i (awaddr), .s_axi_awprot_i (awprot), .s_axi_awvalid_i (awvalid), .s_axi_awready_o (awready),
    .s_axi_wdata_i (wdata), .s_axi_wstrb_i (wstrb), .s_axi_wvalid_i (wvalid), .s_axi_wready_o (wready),
    .s_axi_bresp_o (bresp), .s_axi_bvalid_o (bvalid), .s_axi_bready_i (bready),
    .s_axi_araddr_i (araddr), .s_axi_arprot_i (arprot), .s_axi_arvalid_i (arvalid), .s_axi_arready_o (arready),
    .s_axi_rdata_o (rdata), .s_axi_rresp_o (rresp), .s_axi_rvalid_o (rvalid), .s_axi_rready_i (rready),
    .wr_en_o (s_wr_en), .wr_addr_o (s_wr_addr), .wr_data_o (s_wr_data),
    .rd_en_o (s_rd_en), .rd_addr_o (s_rd_addr), .rd_data_i (rd_data));
  axil_bfm #(.ADDR_W(ADDR_W)) bfm (
    .clk, .rst_n, .awaddr, .awprot, .awvalid, .awready, .wdata, .wstrb, .wvalid, .wready, .bresp, .bvalid, .bready,
    .araddr, .arprot, .arvalid, .arready, .rdata, .rresp, .rvalid, .rready);

  // ---------------------------------------------------------------------------------------------
  // model state (= DUT register state between two posedges)
  // ---------------------------------------------------------------------------------------------
  longint unsigned m_cfg[int];          // by address
  int              m_lut[64];
  bit [5:0]        m_err;
  bit              m_done;
  longint unsigned m_runs, m_beh, m_ith, m_cyh;

  function automatic void m_reset();
    foreach (cfgs[i]) m_cfg[cfgs[i]] = 0;
    m_cfg[A_ITMAX] = 20;
    m_cfg[A_FLAGS] = 1;
    foreach (m_lut[i]) m_lut[i] = 0;
    m_err = 0; m_done = 0; m_runs = 0; m_beh = 0; m_ith = 0; m_cyh = 0;
  endfunction

  function automatic bit m_cfg_ok();
    return m_cfg[A_ITMAX] >= 1 && m_cfg[A_ITMAX] <= 63 && m_cfg[A_FLAGS][1:0] != 3;
  endfunction

  function automatic logic [31:0] m_read(int a);
    if (a >= 'h100 && a < 'h200) return 32'(m_lut[(a >> 2) & 63]);
    if (a >= 256) return 0;
    case (a & 'hFC)
      A_ID:     return 32'h4645_0001;
      A_CONFIG: return {8'd0, 4'(LZ), 4'd0, 4'(G), 4'(W_CH), 8'd100};
      A_STATUS: return {29'd0, m_err != 0, m_done, busy_i || done_i};
      A_ERR:    return 32'(m_err);
      A_RUNS:   return 32'(m_runs);
      A_CODEID: return {16'd0, 8'(NB), 8'(MB)};
      A_HASH:   return CODE_HASH;
      A_SEEDL, A_SEEDH, A_F0L, A_F0H, A_NFR, A_MFE, A_ITMAX, A_FLAGS, A_CHCFG, A_SOF: return 32'(m_cfg[a & 'hFC]);
      A_FRAMES: return c_fr;
      A_FE:     return c_fe;
      A_FEI:    return c_fei;
      A_UNDET:  return c_ud;
      A_OK:     return c_ok;
      A_ITMOK:  return 32'(c_itm);
      A_RANGE:  return c_rg;
      A_BEL:    return c_be[31:0];
      A_BEH:    return 32'(m_beh);
      A_ITL:    return c_it[31:0];
      A_ITH:    return 32'(m_ith);
      A_CYL:    return c_cyc[31:0];
      A_CYH:    return 32'(m_cyh);
      default:  return 0;
    endcase
  endfunction

  // value stored for a write (reserved bits not stored)
  function automatic longint unsigned m_store(int a, logic [31:0] d);
    case (a)
      A_FLAGS: return d[2:0];
      A_CHCFG: return {d[9:8], 2'b00, d[5:0]};
      A_SOF:   return d[23:0];
      default: return d;
    endcase
  endfunction

  tb_checker c_rd = new("rd_data"), c_ctl = new("start_stop_done"), c_cfg = new("cfg_outputs"), c_tw = new("table_write"),
             c_axi = new("axi_reads"), c_cov = new("coverage");
  int cov[string];
  function automatic void hit(string k);
    if (cov.exists(k)) cov[k]++; else cov[k] = 1;
  endfunction

  // ---------------------------------------------------------------------------------------------
  // stimulus
  // ---------------------------------------------------------------------------------------------
  int pwr = 60, pctrl = 8, runmax = 40, maxd = 3;

  function automatic logic [31:0] draw_value(int a);
    int u = $urandom_range(99);
    if (a >= A_LUT && a < 'h200)
      return (u < 60) ? 32'($urandom_range(2 * LCH) - LCH) : (u < 70) ? 32'(-LCH - 1) : (u < 80) ? 32'(LCH + 1) :
             $urandom;
    case (a)
      A_ITMAX: begin
        longint v[7] = '{0, 1, 20, 63, 64, 65, 32'hFFFF_FFFF};
        return (u < 70) ? 32'(v[$urandom_range(6)]) : (u < 85) ? $urandom_range(1, 63) : $urandom;
      end
      A_FLAGS: return (u < 70) ? 32'({1'($urandom), 2'($urandom_range(2))}) : $urandom;
      A_CTRL:  return (u < 50) ? 32'h1 : (u < 70) ? 32'h2 : (u < 80) ? 32'h3 : (u < 85) ? 32'h0 : $urandom;
      A_ERR:   return (u < 40) ? 32'h3F : $urandom;
      default: return $urandom;
    endcase
  endfunction

  function automatic int draw_addr();
    int u = $urandom_range(99), a;
    if (u < pctrl) a = A_CTRL;
    else if (u < 30) a = cfgs[$urandom_range(cfgs.size() - 1)];
    else if (u < 38) a = A_ERR;
    else if (u < 50) a = A_LUT + 4 * $urandom_range(63);
    else if (u < 62) a = A_TAB + 4 * $urandom_range(511);
    else if (u < 88) a = regs[$urandom_range(regs.size() - 1)];
    else if (u < 94) a = $urandom_range(0, 255);
    else a = $urandom_range('h200, 'h7FF);
    if ($urandom_range(9) == 0) a = (a & ~3) | $urandom_range(3);
    return a;
  endfunction

  function automatic int draw_raddr();
    int u = $urandom_range(99);
    if (u < 50) begin
      int p[] = '{A_BEL, A_BEH, A_ITL, A_ITH, A_CYL, A_CYH, A_STATUS, A_ERR};
      return p[$urandom_range(p.size() - 1)];
    end
    if (u < 80) return regs[$urandom_range(regs.size() - 1)] | ($urandom_range(9) == 0 ? $urandom_range(3) : 0);
    if (u < 90) return A_LUT + 4 * $urandom_range(63);
    return $urandom_range(4095);
  endfunction

  // fake fer_loop: next-cycle values decided at negedge, applied at posedge
  bit  n_busy = 0, n_done = 0;
  int  rem = 0;
  longint cyc = 0, n_cyc = 100000;

  always @(posedge clk) if (rst_n) begin
    busy_i <= n_busy;
    done_i <= n_done;
    if ($urandom_range(99) < 30) begin
      case ($urandom_range(9))
        0: c_fr <= $urandom; 1: c_fe <= $urandom; 2: c_fei <= $urandom; 3: c_ud <= $urandom; 4: c_ok <= $urandom;
        5: c_rg <= $urandom; 6: c_itm <= 6'($urandom);
        default: begin c_be <= {$urandom, $urandom}; c_it <= {$urandom, $urandom}; c_cyc <= {$urandom, $urandom}; end
      endcase
    end
    if (!via_axi) begin
      d_wr_en <= 1'b0;
      if ($urandom_range(99) < pwr) begin
        automatic int a = draw_addr();
        d_wr_en   <= 1'b1;
        d_wr_addr <= ADDR_W'(a);
        d_wr_data <= draw_value(a & 'hFFC);
      end else begin
        d_wr_addr <= ADDR_W'($urandom);
        d_wr_data <= $urandom;
      end
      d_rd_en   <= 1'($urandom);
      d_rd_addr <= ADDR_W'(draw_raddr());
    end
  end

  // expected read data of the AXI reads, in order
  logic [31:0] exp_axi[$];

  // ---------------------------------------------------------------------------------------------
  // compare (negedge) and model step
  // ---------------------------------------------------------------------------------------------
  always @(negedge clk) if (rst_n) begin
    automatic int a_w = int'(wr_addr), a_r = int'(rd_addr), wreg = (a_w < 256) ? (a_w & 'hFC) : -1;
    automatic bit ctrl_wr = wr_en && wreg == A_CTRL, start_req = ctrl_wr && wr_data[0];
    automatic bit busy = busy_i;
    automatic bit e_start = start_req && !busy && m_cfg_ok(), e_stop = ctrl_wr && wr_data[1] && busy;
    automatic bit is_cfg = wr_en && wreg >= A_SEEDL && wreg <= A_SOF;
    automatic bit is_lut = wr_en && a_w >= A_LUT && a_w < 'h200;
    automatic bit is_tab = wr_en && a_w >= A_TAB && ((a_w >> 2) & 63) != 63;
    automatic logic signed [7:0] lx = wr_data[7:0];
    automatic bit oor = lx > LCH || lx < -LCH;
    automatic bit [5:0] eset = 0;
    automatic logic [31:0] exp_rd = m_read(a_r);
    automatic logic [64*W_CH-1:0] exp_lut;
    automatic bit cfg_ok;

    // ---- compare
    // (AXI = 1: axil_slave's address register is a datapath register, unknown until the first AR)
    if ($isunknown(rd_addr)) ;
    else if (rd_data === exp_rd) c_rd.pass();
    else c_rd.fail($sformatf("cycle %0d addr 0x%0h: rd_data 0x%08h, model 0x%08h", cyc, a_r, rd_data, exp_rd));
    if (via_axi && rd_en) exp_axi.push_back(exp_rd);
    if (start_o === e_start && stop_o === e_stop && dst_o === m_done) c_ctl.pass();
    else c_ctl.fail($sformatf("cycle %0d: start %b stop %b done_sticky %b, model %b %b %b", cyc, start_o, stop_o, dst_o,
                              e_start, e_stop, m_done));
    foreach (m_lut[i]) exp_lut[i * W_CH +: W_CH] = W_CH'(m_lut[i]);
    cfg_ok = seed_o === {32'(m_cfg[A_SEEDH]), 32'(m_cfg[A_SEEDL])} && f0_o === {32'(m_cfg[A_F0H]), 32'(m_cfg[A_F0L])} &&
             nfr_o === 32'(m_cfg[A_NFR]) && mfe_o === 32'(m_cfg[A_MFE]) && itmax_o === 6'(m_cfg[A_ITMAX]) &&
             et_o === 2'(m_cfg[A_FLAGS]) && zero_o === m_cfg[A_FLAGS][2] && npt_o === 6'(m_cfg[A_CHCFG]) &&
             ob_o === 2'(m_cfg[A_CHCFG] >> 8) && sof_o === 24'(m_cfg[A_SOF]) && lut_o === exp_lut;
    if (cfg_ok) c_cfg.pass();
    else c_cfg.fail($sformatf("cycle %0d: cfg outputs seed %h f0 %h nfr %h mfe %h itmax %0d et %0d zero %b npt %0d ob %0d sof %h differ from the model (or lut_o)",
                              cyc, seed_o, f0_o, nfr_o, mfe_o, itmax_o, et_o, zero_o, npt_o, ob_o, sof_o));
    if (tw_en_o === (is_tab && !busy) &&
        (!(is_tab && !busy) || (tw_s_o === 3'(a_w >> 8) && tw_j_o === 6'(a_w >> 2) && tw_d_o === wr_data)))
      c_tw.pass();
    else c_tw.fail($sformatf("cycle %0d addr 0x%0h busy %b: tw_en %b s %0d j %0d d %h", cyc, a_w, busy, tw_en_o, tw_s_o,
                             tw_j_o, tw_d_o));

    // ---- coverage
    if (e_start) hit("start");
    if (start_req && busy) hit("start_busy");
    if (start_req && !busy && !m_cfg_ok()) begin
      hit("bad_cfg");
      if (m_cfg[A_ITMAX] == 0) hit("bad_itmax0");
      if (m_cfg[A_ITMAX] > 63) hit("bad_itmax64");
      if (m_cfg[A_FLAGS][1:0] == 3 && m_cfg[A_ITMAX] >= 1 && m_cfg[A_ITMAX] <= 63) hit("bad_et3");
    end
    if (e_stop) hit("stop");
    if (ctrl_wr && wr_data[1] && !busy) hit("stop_idle");
    if (ctrl_wr && done_i) hit("ctrl_in_done_cycle");
    if (e_start && done_i) hit("start_in_done_cycle");
    if (ctrl_wr && !e_start && done_i) hit("nostart_ctrl_in_done_cycle");
    if (is_cfg && busy) hit("cfg_busy");
    if (is_cfg && !busy) hit("cfg_idle");
    if (is_tab && busy) hit("tab_busy");
    if (is_tab && !busy) hit("tab_write");
    if (wr_en && a_w >= A_TAB && ((a_w >> 2) & 63) == 63) hit("tab_j63");
    if (is_lut && busy) hit(oor ? "lut_busy_oor" : "lut_busy");
    if (is_lut && !busy && oor) hit("llr_range");
    if (done_i) hit("done");
    if (rd_en && a_r == A_BEH && 16'(m_beh) != c_be[47:32]) hit("pair_moved");
    if (rd_en && a_r == A_ITH && 8'(m_ith) != c_it[39:32]) hit("pair_moved");
    if (rd_en && a_r == A_CYH && 16'(m_cyh) != c_cyc[47:32]) hit("pair_moved");
    if (rd_en && a_r >= A_LUT && a_r < 'h200 && exp_rd[31]) hit("lut_read_neg");
    if (busy && rem == 0 && wr_en) hit("write_last_busy");

    // ---- model step (posedge)
    eset[0] = start_req && busy;
    eset[1] = start_req && !busy && !m_cfg_ok();
    eset[2] = is_cfg && busy;
    eset[3] = is_tab && busy;
    eset[4] = is_lut && busy;
    eset[5] = is_lut && !busy && oor;
    if (wr_en && wreg == A_ERR && (wr_data[5:0] & m_err) != 0) hit("w1c");
    for (int b = 0; b < 6; b++) if (eset[b]) hit($sformatf("err_%0d", b));
    m_err = (m_err & ~((wr_en && wreg == A_ERR) ? wr_data[5:0] : 6'd0)) | eset;
    if (done_i && !e_start) m_done = 1;
    else if (ctrl_wr && !busy) m_done = 0;
    if (done_i) m_runs = (m_runs + 1) & 64'hFFFF_FFFF;
    if (rd_en && a_r < 256) begin
      if ((a_r & 'hFC) == A_BEL) m_beh = c_be[47:32];
      if ((a_r & 'hFC) == A_ITL) m_ith = c_it[39:32];
      if ((a_r & 'hFC) == A_CYL) m_cyh = c_cyc[47:32];
    end
    if (is_cfg && !busy) m_cfg[wreg] = m_store(wreg, wr_data);
    if (is_lut && !busy) m_lut[(a_w >> 2) & 63] = (lx > LCH) ? LCH : (lx < -LCH) ? -LCH : int'(lx);

    // ---- fake loop: next cycle
    n_done = 0;
    if (e_start) begin
      n_busy = 1;
      rem = $urandom_range(0, runmax);
    end else if (busy) begin
      if (e_stop && rem > 3) rem = $urandom_range(0, 3);
      if (rem == 0) begin n_busy = 0; n_done = 1; end
      else rem--;
    end
    cyc++;
  end

  // ---------------------------------------------------------------------------------------------
  // AXI4-Lite traffic (AXI = 1)
  // ---------------------------------------------------------------------------------------------
  task automatic axi_traffic();
    while (cyc < n_cyc) begin
      bfm.maxd = $urandom_range(0, maxd);
      if ($urandom_range(99) < pwr) begin
        automatic int a = draw_addr();
        bfm.write0(ADDR_W'(a), draw_value(a & 'hFFC));
      end else begin
        automatic logic [31:0] d, e;
        bfm.read(ADDR_W'(draw_raddr()), d);
        if (exp_axi.size() == 0) c_axi.fail("read returned without a read strobe");
        else begin
          e = exp_axi.pop_front();
          if (d === e) c_axi.pass(); else c_axi.fail($sformatf("cycle %0d: BFM read 0x%08h, model 0x%08h", cyc, d, e));
        end
      end
    end
  endtask

  initial begin
    automatic string req[$] = '{"start", "start_busy", "bad_cfg", "bad_itmax0", "bad_itmax64", "bad_et3", "stop",
                                "stop_idle", "cfg_busy", "cfg_idle", "tab_busy", "tab_write", "tab_j63", "lut_busy",
                                "lut_busy_oor", "llr_range", "done", "pair_moved", "lut_read_neg", "w1c", "err_0",
                                "err_1", "err_2", "err_3", "err_4", "err_5"};
    automatic int axi = 0;
    void'(tb_seed_from_plusarg());
    void'($value$plusargs("N_CYC=%d", n_cyc));
    void'($value$plusargs("PWR=%d", pwr));
    void'($value$plusargs("PCTRL=%d", pctrl));
    void'($value$plusargs("RUNMAX=%d", runmax));
    void'($value$plusargs("AXI=%d", axi));
    void'($value$plusargs("MAXD=%d", maxd));
    via_axi = axi != 0;
    if (!via_axi) begin
      req.push_back("ctrl_in_done_cycle");
      req.push_back("start_in_done_cycle");
      req.push_back("nostart_ctrl_in_done_cycle");
      req.push_back("write_last_busy");
    end
    $display("tb_fer_csr: code %s G %0d W_CH %0d cycles %0d pwr %0d pctrl %0d runmax %0d axi %0d maxd %0d",
             CODE_NAME, G, W_CH, n_cyc, pwr, pctrl, runmax, axi, maxd);
    m_reset();
    repeat (3) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    if (via_axi) begin
      axi_traffic();
      @(negedge clk);
      if (exp_axi.size() == 0) c_axi.pass(); else c_axi.fail($sformatf("%0d read strobes without a BFM read", exp_axi.size()));
    end else begin
      wait (cyc >= n_cyc);
      c_axi.pass();
    end
    foreach (req[i]) begin
      if (cov.exists(req[i])) c_cov.pass();
      else c_cov.fail($sformatf("coverage item %s never happened", req[i]));
    end
    begin
      automatic string s = "COVERAGE";
      foreach (cov[k]) s = {s, $sformatf(" %s=%0d", k, cov[k])};
      $display("%s", s);
    end
    void'(tb_final_report('{c_rd, c_ctl, c_cfg, c_tw, c_axi, c_cov}));
    $finish;
  end
endmodule
