// fer_cmp: FER loop result compare and counters (L1), docs/spec/fer_arch.md 2.3, 3.
//
// Inputs per frame, in frame order:
//   h_*  the out_pack output stream of the decoder (out_info = 1, stat_en = 1): KB = K / 64 information beats (bit j
//        of beat b = decoded information bit 64 b + j), then one status beat {word 1, word 0}, word 0 = [5:0] iters,
//        [6] ok, [26:16] nunsat (golden g_status)
//   r_*  the reference message of the same frame (dp_gen beats, same bit order)
// Information beats are taken from both streams together (join: h_ready_o = r_valid_i, r_ready_o = h_valid_i in the
// information part); popcount of the XOR (popcnt N 64, PIPE 1) adds to the frame's information bit errors nei. The
// status beat is taken from h alone; in that cycle the frame result is formed (nei including the popcount of the
// last information beat) and appears on fr_* in the next cycle (fr_valid_o 1 cycle):
//   fr_fe_o = (nunsat != 0) || (nei != 0)   (= the codeword has a bit error, fer_arch.md 3)
//   fr_cnt_o = the frame is counted (counters were not frozen when it arrived)
// Counters (cycle after fr_valid_o, counted frames only): frames, fe, fe_info (nei != 0), undet (ok && fe), ok, be
// (sum nei), iters (sum), itmax_ok (largest iters of an ok frame). They freeze (frz) after the frame that makes
// frames = nfr or, with max_fe != 0, fe >= max_fe (model/tools/fer.c stop rule); hit_o = the max_fe condition.
// wr_done_o: 1 cycle after the KB-th information beat and after the status beat (the two write commands of out_pack:
// the axi_wr_eng done_o it would get).
// clr_i (run start): clears counters, frame position, frz, hit; samples nfr_i, max_fe_i.
// Reset: control (position, valid, counters, frz, hit). Record fields and limits are enable-only datapath.
// Simulation-only checks (tag first): FC_X X on a valid input after reset.
module fer_cmp #(
  parameter  int K   = ldpc_code_pkg::K,        // information bits (multiple of 64)
  localparam int NEW = $clog2(K + 1)            // nei width
) (
  input  logic           clk,
  input  logic           rst_n,
  input  logic           clr_i,
  input  logic [31:0]    nfr_i,
  input  logic [31:0]    max_fe_i,
  input  logic           h_valid_i,
  output logic           h_ready_o,
  input  logic [63:0]    h_data_i,
  input  logic           r_valid_i,
  output logic           r_ready_o,
  input  logic [63:0]    r_data_i,
  output logic           wr_done_o,
  output logic           fr_valid_o,
  output logic [31:0]    fr_idx_o,
  output logic [NEW-1:0] fr_nei_o,
  output logic           fr_ok_o,
  output logic [5:0]     fr_iters_o,
  output logic [10:0]    fr_nunsat_o,
  output logic           fr_fe_o,
  output logic           fr_cnt_o,
  output logic [31:0]    cnt_frames_o,
  output logic [31:0]    cnt_fe_o,
  output logic [31:0]    cnt_fe_info_o,
  output logic [31:0]    cnt_undet_o,
  output logic [31:0]    cnt_ok_o,
  output logic [47:0]    cnt_be_o,
  output logic [39:0]    cnt_iters_o,
  output logic [5:0]     cnt_itmax_ok_o,
  output logic           hit_o,
  output logic           frz_o
);
  localparam int KB  = K / 64;
  localparam int BCW = $clog2(KB + 1);

  if (K < 64 || K % 64 != 0) $error("fer_cmp: K=%0d must be a positive multiple of 64", K);

  logic [BCW-1:0] bc_q;                   // beat of the frame: 0 .. KB-1 information, KB status
  logic           info, hs_i, hs_s;
  assign info      = int'(bc_q) < KB;
  assign h_ready_o = info ? r_valid_i : 1'b1;
  assign r_ready_o = info && h_valid_i;
  assign hs_i      = info && h_valid_i && r_valid_i;
  assign hs_s      = !info && h_valid_i;

  // ---- information bit errors
  logic       pc_v;
  logic [6:0] pc_c;
  popcnt #(.N(64), .PIPE(1)) u_pc (
    .clk, .rst_n, .valid_i (hs_i), .x_i (h_data_i ^ r_data_i), .valid_o (pc_v), .cnt_o (pc_c));

  logic [NEW-1:0] nei_q, nei_f;
  assign nei_f = nei_q + (pc_v ? NEW'(pc_c) : NEW'(0));

  // ---- frame record
  logic           fv_q, fok_q, ffe_q, fcnt_q, wd_q, frz_q, hit_q;
  logic [31:0]    idx_q, fidx_q, nfr_q, mfe_q;
  logic [NEW-1:0] fnei_q;
  logic [5:0]     fit_q, itm_q;
  logic [10:0]    fns_q;
  logic [31:0]    c_fr, c_fe, c_fei, c_ud, c_ok;
  logic [47:0]    c_be;
  logic [39:0]    c_it;
  logic [31:0]    fr_n, fe_n;
  assign fr_n = c_fr + 32'd1;
  assign fe_n = c_fe + 32'(ffe_q);

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      bc_q  <= '0;
      nei_q <= '0;
      idx_q <= '0;
      fv_q  <= 1'b0;
      wd_q  <= 1'b0;
      frz_q <= 1'b0;
      hit_q <= 1'b0;
      c_fr  <= '0; c_fe <= '0; c_fei <= '0; c_ud <= '0; c_ok <= '0; c_be <= '0; c_it <= '0; itm_q <= '0;
    end else if (clr_i) begin
      bc_q  <= '0;
      nei_q <= '0;
      idx_q <= '0;
      fv_q  <= 1'b0;
      wd_q  <= 1'b0;
      frz_q <= 1'b0;
      hit_q <= 1'b0;
      c_fr  <= '0; c_fe <= '0; c_fei <= '0; c_ud <= '0; c_ok <= '0; c_be <= '0; c_it <= '0; itm_q <= '0;
    end else begin
      fv_q <= hs_s;
      wd_q <= (hs_i && int'(bc_q) == KB - 1) || hs_s;
      if (hs_i || hs_s) bc_q <= hs_s ? '0 : bc_q + BCW'(1);
      nei_q <= hs_s ? '0 : nei_f;
      if (hs_s) idx_q <= idx_q + 32'd1;
      if (fv_q && fcnt_q) begin
        c_fr  <= fr_n;
        c_fe  <= fe_n;
        c_fei <= c_fei + 32'(fnei_q != '0);
        c_ud  <= c_ud + 32'(fok_q && ffe_q);
        c_ok  <= c_ok + 32'(fok_q);
        c_be  <= c_be + 48'(fnei_q);
        c_it  <= c_it + 40'(fit_q);
        if (fok_q && fit_q > itm_q) itm_q <= fit_q;
        if (fr_n == nfr_q || (mfe_q != '0 && fe_n >= mfe_q)) frz_q <= 1'b1;
        if (mfe_q != '0 && fe_n >= mfe_q) hit_q <= 1'b1;
      end
    end

  always_ff @(posedge clk) begin
    if (clr_i) begin
      nfr_q <= nfr_i;
      mfe_q <= max_fe_i;
    end
    if (hs_s) begin
      fidx_q <= idx_q;
      fnei_q <= nei_f;
      fok_q  <= h_data_i[6];
      fit_q  <= h_data_i[5:0];
      fns_q  <= h_data_i[26:16];
      ffe_q  <= (h_data_i[26:16] != '0) || (nei_f != '0);
      fcnt_q <= !frz_q;
    end
  end

  assign wr_done_o      = wd_q;
  assign fr_valid_o     = fv_q;
  assign fr_idx_o       = fidx_q;
  assign fr_nei_o       = fnei_q;
  assign fr_ok_o        = fok_q;
  assign fr_iters_o     = fit_q;
  assign fr_nunsat_o    = fns_q;
  assign fr_fe_o        = ffe_q;
  assign fr_cnt_o       = fcnt_q;
  assign cnt_frames_o   = c_fr;
  assign cnt_fe_o       = c_fe;
  assign cnt_fe_info_o  = c_fei;
  assign cnt_undet_o    = c_ud;
  assign cnt_ok_o       = c_ok;
  assign cnt_be_o       = c_be;
  assign cnt_iters_o    = c_it;
  assign cnt_itmax_ok_o = itm_q;
  assign hit_o          = hit_q;
  assign frz_o          = frz_q;

`ifndef SYNTHESIS
  always @(posedge clk)
    if (rst_n === 1'b1 && ($isunknown(h_valid_i) || $isunknown(r_valid_i) || $isunknown(clr_i)))
      $error("FC_X fer_cmp %m: X on a valid / clr input");
`endif
endmodule
