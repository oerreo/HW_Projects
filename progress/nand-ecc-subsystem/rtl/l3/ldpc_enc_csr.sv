// ldpc_enc_csr: register file and call control of the IP3 top ldpc_enc_top (L3), docs/spec/ip3_arch.md 5 (register
// map 5.1, call rules 5.2, DDR lengths 5.3, errors 5.4). Same frame as ldpc_dec_csr (ip1_arch.md 8.1, 8.2, 8.6):
// done_sticky priority, W1C with set winning, undefined addresses read 0, WSTRB ignored, C_CHK check stage.
//
// Input: the register access interface of axil_slave (one write and one read strobe per cycle). Every register action
// happens in the cycle of the strobe; a read in the same cycle as a write returns the state before that write.
// Registers are in the first 256 bytes; address bits [1:0] are ignored.
//
//   0x00 ID         R      0x4C45_0001 ("LE", version 1)
//   0x04 CONFIG     R      [7:0] FCLK_MHZ, [23:20] log2 Z
//   0x08 CTRL       W      bit0 start, [7:4] op (1 = ENCODE, DDR batch; any other op = BAD_OP); reads 0
//   0x0C STATUS     R      bit0 busy (check or call), bit1 done_sticky, bit2 err_any (ERR != 0)
//   0x10 ERR        R/W1C  bit0 START_BUSY, bit1 BAD_OP, bit2 BAD_DESC, bit3 MISALIGN, bit4 RD_RESP, bit5 WR_RESP
//   0x14 CYCLES     R      cycles of the last accepted call [31:0] (CTRL write s .. end e, check included)
//   0x18 RD_STALL   R      cycles of the last call in which the core waited for an information beat (rd_stall_ev_i)
//   0x1C WR_STALL   R      cycles of the last call in which a codeword beat waited for the write engine (wr_stall_ev_i)
//   0x20 OPS        R      completed calls
//   0x24 CODE_ID    R      [7:0] MB, [15:8] NB
//   0x28 CODE_HASH  R      FNV-1a 32 of the shift table (ldpc_code_pkg::CODE_HASH, same value as IP1)
//   0x2C CYCLES_HI  R      CYCLES [63:32]
//   0x40 IN_ADDR    RW     information bits (8-byte aligned)
//   0x44 OUT_ADDR   RW     codewords (8-byte aligned)
//   0x4C NCW        RW     32 bits as written; legal 1..65535
//   0x74 NCW_DONE   R      codewords of the call whose write is complete (B received)
//   other                  read 0, write ignored (0x48 STAT_ADDR of IP1 does not exist here)
//
// Call state. A CTRL write with start = 1 and op = 1 in cycle s while idle is accepted: IN_ADDR, OUT_ADDR, NCW are
// latched into the op_* outputs (valid from s + 1 until the next accepted call), done_sticky, CYCLES, RD_STALL,
// WR_STALL and NCW_DONE are cleared, STATUS.busy = 1 from s + 1. Check s + 1 .. v, v = s + C_CHK: in s + 1 the
// constant products (shift-add) and the 33-bit end addresses go into one register stage; in v the verdict:
//   BAD_DESC  NCW 0 or > 65535, IN_ADDR + IS * NCW > 2^32, OUT_ADDR + OS * NCW > 2^32
//             (IS = K / 8 input bytes per codeword, OS = N / 8 rounded up to a multiple of 8: output stride)
//   MISALIGN  IN_ADDR or OUT_ADDR [2:0] != 0
// Both are set independently in v (visible v + 1); then no start, STATUS.busy = 0 from v + 1, no done,
// CYCLES = C_CHK. A legal descriptor gives start_o in v and busy_o = 1 from v + 1 up to and including the
// call_end_i cycle e. "Idle" for a CTRL write: no check and no call, or the call_end_i cycle itself.
// CTRL write while idle: clears done_sticky (wins over call_end_i of the same cycle), except a start with an op
// other than 1 (BAD_OP in s, nothing else changes). CTRL write with start = 1 while busy: START_BUSY, ignored (also
// BAD_OP if op != 1). CTRL write with start = 0 while busy: no effect.
// ERR: W1C; a set wins over a clear of the same bit in the same cycle. RD_RESP / WR_RESP from their event inputs.
// Counters: CYCLES (64 bit), RD_STALL, WR_STALL count the cycles s + 1 .. e (stall counters only with their event),
// so CYCLES = e - s; RD_STALL / WR_STALL wrap at 2^32. OPS counts call ends (visible e + 1, as done_sticky).
// NCW_DONE += 1 at every cw_done_i.
// Reset: all registers 0; ID, CONFIG, CODE_ID, CODE_HASH are constants. The latched op_* outputs and the check stage
// are datapath registers (loaded at s / s + 1, used only while the check or the call runs).
// Simulation-only checks (tag first): CSR_END call_end_i while no call runs, CSR_CW cw_done_i while no call runs.
module ldpc_enc_csr
  import ldpc_code_pkg::*;
#(
  parameter  int ADDR_W   = 12,                 // AXI4-Lite byte address width 8..32
  parameter  int FCLK_MHZ = 100,                // CONFIG only, 1..255
  parameter  int C_CHK    = 2                   // descriptor check cycles s + 1 .. s + C_CHK, 2..15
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
  output logic [15:0]         op_ncw_o,
  output logic [31:0]         op_in_bytes_o,    // IS * NCW, valid from s + 2 (so at start_o)
  // events of the current cycle
  input  logic                cw_done_i,        // a codeword's write is complete
  input  logic                rd_resp_ev_i,     // read beat with RRESP[1]
  input  logic                wr_resp_ev_i,     // write response with BRESP[1]
  input  logic                rd_stall_ev_i,
  input  logic                wr_stall_ev_i
);
  if (ADDR_W < 8 || ADDR_W > 32) $error("ldpc_enc_csr: ADDR_W=%0d must be 8..32", ADDR_W);
  if (FCLK_MHZ < 1 || FCLK_MHZ > 255) $error("ldpc_enc_csr: FCLK_MHZ=%0d must be 1..255", FCLK_MHZ);
  if (C_CHK < 2 || C_CHK > 15) $error("ldpc_enc_csr: C_CHK=%0d must be 2..15", C_CHK);
  if (NB > 255 || MB > 255) $error("ldpc_enc_csr: MB=%0d, NB=%0d do not fit CODE_ID", MB, NB);
  if (K % 64 != 0) $error("ldpc_enc_csr: K=%0d must be a multiple of 64", K);

  // ---- constants
  localparam int          IS    = K / 8;                     // input bytes per codeword (multiple of 8)
  localparam int          OS    = (N / 8 + 7) / 8 * 8;       // output stride (OB = N / 8 rounded up to 8)
  localparam logic [31:0] ID_VAL      = 32'h4C45_0001;
  localparam logic [31:0] CONFIG_VAL  = {8'd0, 4'(LZ), 12'd0, 8'(FCLK_MHZ)};
  localparam logic [31:0] CODE_ID_VAL = {16'd0, 8'(NB), 8'(MB)};
  localparam int          ERR_W = 6;
  localparam int          CC_W  = $clog2(C_CHK + 1);

  // x * k for a constant k as a sum of shifted copies of x (no runtime multiplier)
  function automatic logic [47:0] cmul(input logic [15:0] x, input int k);
    logic [47:0] s = '0;
    for (int i = 0; i < 31; i++)
      if (k[i]) s = s + (48'(x) << i);
    return s;
  endfunction

  // register word offsets (byte offset / 4)
  localparam logic [5:0] R_ID = 6'h00, R_CONFIG = 6'h01, R_CTRL = 6'h02, R_STATUS = 6'h03, R_ERR = 6'h04,
                         R_CYCLES = 6'h05, R_RDSTALL = 6'h06, R_WRSTALL = 6'h07, R_OPS = 6'h08, R_CODE_ID = 6'h09,
                         R_HASH = 6'h0A, R_CYC_HI = 6'h0B, R_IN = 6'h10, R_OUT = 6'h11, R_NCW = 6'h13,
                         R_NDONE = 6'h1D;
  localparam int E_START_BUSY = 0, E_BAD_OP = 1, E_BAD_DESC = 2, E_MISALIGN = 3, E_RD_RESP = 4, E_WR_RESP = 5;

  // ---------------- decode ----------------
  logic        wr_hit, rd_hit;
  logic [5:0]  wr_w, rd_w;
  logic [31:0] wr_a32, rd_a32;
  assign wr_a32 = 32'(wr_addr_i);
  assign rd_a32 = 32'(rd_addr_i);
  assign wr_hit = wr_en_i && (wr_a32[31:8] == 24'd0);
  assign rd_hit = rd_a32[31:8] == 24'd0;
  assign wr_w   = wr_a32[7:2];
  assign rd_w   = rd_a32[7:2];

  // ---------------- descriptor registers ----------------
  logic [31:0] in_r, out_r, ncw_r;

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      in_r  <= '0;
      out_r <= '0;
      ncw_r <= '0;
    end else if (wr_hit) begin
      case (wr_w)
        R_IN:    in_r  <= wr_data_i;
        R_OUT:   out_r <= wr_data_i;
        R_NCW:   ncw_r <= wr_data_i;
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

  // ---------------- latched descriptor (from s + 1) and check stage (from s + 2) ----------------
  logic [31:0] ncw_l;
  logic [32:0] in_end_q, out_end_q;
  logic        rng_ok_q;

  always_ff @(posedge clk) begin
    if (acc) begin
      op_in_addr_o  <= in_r;
      op_out_addr_o <= out_r;
      ncw_l         <= ncw_r;
    end
    if (stage) begin
      in_end_q      <= {1'b0, op_in_addr_o} + 33'(cmul(ncw_l[15:0], IS));
      out_end_q     <= {1'b0, op_out_addr_o} + 33'(cmul(ncw_l[15:0], OS));
      rng_ok_q      <= (ncw_l != 32'd0) && (ncw_l <= 32'd65535);
      op_in_bytes_o <= 32'(cmul(ncw_l[15:0], IS));
    end
  end
  assign op_ncw_o = ncw_l[15:0];

  // verdict (v): end address <= 2^32
  function automatic logic fits(input logic [32:0] e);
    return !e[32] || e[31:0] == 32'd0;
  endfunction
  assign desc_ok = rng_ok_q && fits(in_end_q) && fits(out_end_q);
  assign al_ok   = (op_in_addr_o[2:0] == 3'd0) && (op_out_addr_o[2:0] == 3'd0);

  always_comb begin
    err_set               = '0;
    err_set[E_START_BUSY] = start_req && !idle;
    err_set[E_BAD_OP]     = start_req && !op_ok;
    err_set[E_BAD_DESC]   = verdict && !desc_ok;
    err_set[E_MISALIGN]   = verdict && !al_ok;
    err_set[E_RD_RESP]    = rd_resp_ev_i;
    err_set[E_WR_RESP]    = wr_resp_ev_i;
  end

  // ---------------- state, ERR, counters ----------------
  logic [63:0] cyc_q;
  logic [31:0] rdst_q, wrst_q, ops_q, ndone_q;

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
      ndone_q <= '0;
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
        cyc_q   <= '0;
        rdst_q  <= '0;
        wrst_q  <= '0;
        ndone_q <= '0;
      end else begin
        if (chk_q || busy_q) begin
          cyc_q <= cyc_q + 64'd1;
          if (rd_stall_ev_i) rdst_q <= rdst_q + 32'd1;
          if (wr_stall_ev_i) wrst_q <= wrst_q + 32'd1;
        end
        if (cw_done_i) ndone_q <= ndone_q + 32'd1;
      end
      if (call_end_i) ops_q <= ops_q + 32'd1;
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
        R_NCW:     rd_data_o = ncw_r;
        R_NDONE:   rd_data_o = ndone_q;
        default:   rd_data_o = 32'd0;
      endcase
  end

  logic unused_rd_en;
  assign unused_rd_en = rd_en_i;  // reads have no side effects

`ifndef SYNTHESIS
  always @(posedge clk)
    if (rst_n === 1'b1) begin
      if (call_end_i === 1'b1 && busy_q !== 1'b1)
        $error("CSR_END ldpc_enc_csr %m: call_end_i while no call runs");
      if (cw_done_i === 1'b1 && busy_q !== 1'b1)
        $error("CSR_CW ldpc_enc_csr %m: cw_done_i while no call runs");
    end
`endif

endmodule
