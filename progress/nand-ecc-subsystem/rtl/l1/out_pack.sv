// out_pack: output packer (L1), docs/spec/hierarchy.md 3.3, ip1_arch.md 4.5, 6.6, 8.3. For every finished
// codeword of ldpc_dec_core: hard RAM half -> natural bit order -> DDR byte image (64-bit beats) and the 8-byte
// status record, as write commands and data beats of axi_wr_eng; then releases the hard RAM half.
//
// Codeword record: cw_done_i (core cw_done_o) with st_half_i, st_iters_i, st_ok_i, st_nunsat_i, st_hchg_i and
// st_sat_i (the codeword's llr_sat bit; the caller aligns llr_load sat_cw_o with the codeword order). Records
// queue in a 2-entry FIFO (the core holds at most two finished halves: a third cw_done_i needs a hd_free_o).
// Records are processed in order; per record (call configuration constant during a call):
//   out_en_i   command (hp, OB bytes), OB = N/8 (out_info_i = 0) or K/8 (out_info_i = 1, information columns
//              0 .. NB-MB-1 only), at hp; hp advances by OS = OB rounded up to a multiple of 8 (OS = OB for m128
//              and s32; t8: OB 12, OS 16) so that every command address is 8-byte aligned; then the hard beats: codeword bit j = byte j/8 bit j%8, byte i of the image in
//              lane i mod 8 of beat i/8 (ip1_arch.md 8.3, golden g_pack_bits); bytes of a partial last beat
//              beyond OB are 0 (axi_wr_eng masks them with WSTRB)
//   stat_en_i  command (sp, 8 bytes), then one beat {word 1, word 0}: word 0 = [5:0] iters, [6] ok, [7] llr_sat,
//              [26:16] nunsat, word 1 = [23:0] hchg (golden g_status)
//   hd_free_o  1-cycle pulse when the record's commands are accepted and its last beat is in the output register
//              (all hard words read); the record leaves the FIFO in that cycle. hp += OS, sp += 8.
// start_i (idle, at a call start) loads hp <- out_addr_i, sp <- stat_addr_i.
// done_o: 1-cycle pulse per codeword in order: with the wr_done_i (axi_wr_eng done_o, one per command, in command
// order) of the codeword's last command; with hd_free_o when out_en_i = stat_en_i = 0 (no command).
//
// Hard RAM (core port, RD_LAT 1): hd_re_o / hd_raddr_o -> hd_rdata_i one cycle later; un_a_o (column of the
// read word) -> un_sh_i one cycle later (core un_sh_o, UNL_SH). Word h*NB*D + c*D + b of half h:
//   P = Z  lane i = variable c*Z + (i - un_sh) mod Z: rotated by un_sh with cyc_shift (N = Z, W = 1, PIPE 0),
//          natural bit j of the column = rotated lane j
//   P < Z  lane u = variable c*Z + b + D*u (natural order, strided; un_sh_i ignored)
// Words are read in order 0 .. NW-1 (NW = NB*D or (NB-MB)*D) into the pack register pk (PKW = max(Z, 64) bits:
// one column when Z >= 64, 64/Z columns when Z < 64; a partial group is zero-filled), one word per cycle while the
// group fills; a full pk is moved to the output register in 64-bit chunks; the next group's first read may go in
// the cycle the last chunk moves. Output register: wd_valid_o / wd_ready_i / wd_data_o (valid/ready, data held
// while not accepted).
// Reset: control only (FIFO pointers and count, FSM flags, counters, valid bits). Record fields, pk, the output
// beat and the address pointers are datapath (enable only), meaningful while their valid / state says so.
// Simulation-only checks (tag first): OP_OVF cw_done_i with a full record FIFO, OP_START start_i while busy,
// OP_DONE wr_done_i with no command waiting for it.
module out_pack #(
  parameter  int P      = ldpc_code_pkg::Z,    // lanes, power of two dividing Z
  parameter  int Z      = ldpc_code_pkg::Z,    // lifting size, power of two >= 8
  parameter  int NB     = ldpc_code_pkg::NB,   // block columns
  parameter  int MB     = ldpc_code_pkg::MB,   // block rows (parity columns NB-MB .. NB-1)
  parameter  int AW     = 32,                  // byte address width
  parameter  int LEN_W  = 32,                  // command byte count width
  localparam int D      = (P > 0 && Z % P == 0) ? Z / P : 1,
  localparam int HAW    = $clog2(2 * NB * D),
  localparam int CW     = (NB > 1) ? $clog2(NB) : 1,
  localparam int LZ     = (Z > 1) ? $clog2(Z) : 1,
  localparam int ITER_W = ldpc_pkg::ITER_W,
  localparam int NUNSAT_W = ldpc_pkg::NUNSAT_W,
  localparam int HCHG_W = ldpc_pkg::HCHG_W
) (
  input  logic                clk,
  input  logic                rst_n,
  // call configuration (constant while records are pending)
  input  logic                start_i,         // pulse at a call start (idle): load the address pointers
  input  logic [AW-1:0]       out_addr_i,
  input  logic [AW-1:0]       stat_addr_i,
  input  logic                out_en_i,
  input  logic                stat_en_i,
  input  logic                out_info_i,
  // codeword result (core, in order)
  input  logic                cw_done_i,
  input  logic                st_half_i,
  input  logic [ITER_W-1:0]   st_iters_i,
  input  logic                st_ok_i,
  input  logic [NUNSAT_W-1:0] st_nunsat_i,
  input  logic [HCHG_W-1:0]   st_hchg_i,
  input  logic                st_sat_i,
  // hard RAM read and credit (core)
  output logic                hd_re_o,
  output logic [HAW-1:0]      hd_raddr_o,
  input  logic [P-1:0]        hd_rdata_i,      // RD_LAT 1
  output logic [CW-1:0]       un_a_o,
  input  logic [LZ-1:0]       un_sh_i,         // LATENCY 1
  output logic                hd_free_o,       // pulse: a half released
  // axi_wr_eng command and data
  output logic                cmd_valid_o,
  input  logic                cmd_ready_i,
  output logic [AW-1:0]       cmd_addr_o,
  output logic [LEN_W-1:0]    cmd_bytes_o,
  output logic                wd_valid_o,
  input  logic                wd_ready_i,
  output logic [63:0]         wd_data_o,
  input  logic                wr_done_i,       // axi_wr_eng done_o
  output logic                done_o           // pulse: a codeword's requested output is complete
);
  localparam int N    = NB * Z;
  localparam int K    = (NB - MB) * Z;
  localparam int PKW  = (Z >= 64) ? Z : 64;
  localparam int CPB  = PKW / Z;                       // columns per pack group
  localparam int NCH  = PKW / 64;                      // 64-bit chunks per pack group
  localparam int GW   = CPB * D;                       // words per full group
  localparam int WIW  = $clog2(NB * D + 1);
  localparam int GWW  = (GW > 1) ? $clog2(GW) : 1;
  localparam int CCW  = (CPB > 1) ? $clog2(CPB) : 1;
  localparam int BW   = (D > 1) ? $clog2(D) : 1;
  localparam int CHW  = (NCH > 1) ? $clog2(NCH) : 1;

  // ---- elaboration checks
  if (Z < 8 || (Z & (Z - 1)) != 0) $error("out_pack: Z=%0d must be a power of two >= 8", Z);
  if (P < 2 || Z % P != 0 || (P & (P - 1)) != 0) $error("out_pack: P=%0d must be a power of two >= 2 dividing Z=%0d", P, Z);
  if (MB < 1 || NB <= MB) $error("out_pack: NB=%0d, MB=%0d must satisfy 1 <= MB < NB", NB, MB);
  if (AW < 4 || LEN_W < $clog2(N / 8 + 1)) $error("out_pack: AW=%0d >= 4 and LEN_W=%0d >= %0d required", AW, LEN_W, $clog2(N / 8 + 1));

  // ================================================================================================
  // record FIFO (2 entries)
  // ================================================================================================
  typedef struct packed {
    logic                half;
    logic [ITER_W-1:0]   iters;
    logic                ok;
    logic [NUNSAT_W-1:0] nunsat;
    logic [HCHG_W-1:0]   hchg;
    logic                sat;
  } rec_t;
  rec_t       rq_q [2];
  logic       rq_wp_q, rq_rp_q;
  logic [1:0] rq_n_q;
  logic       pop;
  rec_t       hd;

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      rq_wp_q <= 1'b0;
      rq_rp_q <= 1'b0;
      rq_n_q  <= 2'd0;
    end else begin
      if (cw_done_i) rq_wp_q <= !rq_wp_q;
      if (pop)       rq_rp_q <= !rq_rp_q;
      rq_n_q <= rq_n_q + (cw_done_i ? 2'd1 : 2'd0) - (pop ? 2'd1 : 2'd0);
    end
  always_ff @(posedge clk)
    if (cw_done_i) rq_q[rq_wp_q] <= '{half: st_half_i, iters: st_iters_i, ok: st_ok_i, nunsat: st_nunsat_i,
                                      hchg: st_hchg_i, sat: st_sat_i};
  assign hd = rq_q[rq_rp_q];

  // ================================================================================================
  // record control: act_q = head record in progress; command flags; hard phase; status beat
  // ================================================================================================
  logic           act_q, cmd_h_q, cmd_s_q, hph_q, sb_q;
  logic           start_rec, cmd_hs;
  logic [AW-1:0]  hp_q, sp_q;
  logic [LEN_W-1:0] ob_bytes;
  logic [AW-1:0]    ob_stride;

  assign start_rec   = !act_q && rq_n_q != 2'd0;
  assign ob_bytes    = out_info_i ? LEN_W'(K / 8) : LEN_W'(N / 8);
  assign ob_stride   = out_info_i ? AW'((K / 8 + 7) / 8 * 8) : AW'((N / 8 + 7) / 8 * 8);
  assign cmd_valid_o = act_q && (cmd_h_q || cmd_s_q);
  assign cmd_addr_o  = cmd_h_q ? hp_q : sp_q;
  assign cmd_bytes_o = cmd_h_q ? ob_bytes : LEN_W'(8);
  assign cmd_hs      = cmd_valid_o && cmd_ready_i;

  // ---- read issue and pack register control
  logic [WIW-1:0] wi_q, nw;         // next word to read, words of the image
  logic [GWW-1:0] gw_q;             // words issued in the current group
  logic           iss_all_q;        // all NW words issued
  logic           gi_done_q;        // all words of the current group issued (pk not free until drained)
  logic           pk_full_q;        // pk complete, being moved to the output register
  logic [CHW-1:0] ch_q;             // next chunk
  logic           rv_q, rgl_q;      // read data this cycle; it is the group's last word
  logic [CCW-1:0] rcc_q;            // column of the arriving word within the group
  logic [BW-1:0]  rb_q;             // word of the arriving word within its column
  logic           ob_v_q;           // output register valid
  logic           ob_free, mv, mv_last, mvs, rd_go, w_glast, w_last;

  assign nw      = out_info_i ? WIW'((NB - MB) * D) : WIW'(NB * D);
  assign ob_free = !ob_v_q || wd_ready_i;
  assign mv      = pk_full_q && ob_free;
  assign mv_last = mv && (32'(ch_q) == NCH - 1);
  assign mvs     = act_q && !hph_q && sb_q && ob_free;
  assign rd_go   = act_q && hph_q && !iss_all_q && (!gi_done_q || mv_last);
  assign w_last  = (wi_q == nw - WIW'(1));
  assign w_glast = (32'(gw_q) == GW - 1) || w_last;
  assign pop     = act_q && !hph_q && !sb_q && !cmd_h_q && !cmd_s_q;

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      act_q     <= 1'b0;
      cmd_h_q   <= 1'b0;
      cmd_s_q   <= 1'b0;
      hph_q     <= 1'b0;
      sb_q      <= 1'b0;
      wi_q      <= '0;
      gw_q      <= '0;
      iss_all_q <= 1'b0;
      gi_done_q <= 1'b0;
      pk_full_q <= 1'b0;
      ch_q      <= '0;
      rv_q      <= 1'b0;
      ob_v_q    <= 1'b0;
    end else begin
      // record start / end
      if (start_rec) begin
        act_q     <= 1'b1;
        cmd_h_q   <= out_en_i;
        cmd_s_q   <= stat_en_i;
        hph_q     <= out_en_i;
        sb_q      <= stat_en_i;
        wi_q      <= '0;
        gw_q      <= '0;
        iss_all_q <= 1'b0;
        gi_done_q <= 1'b0;
      end else begin
        if (pop) act_q <= 1'b0;
        if (cmd_hs) begin
          if (cmd_h_q) cmd_h_q <= 1'b0;
          else         cmd_s_q <= 1'b0;
        end
        if (mvs) sb_q <= 1'b0;
        // reads
        if (rd_go) begin
          wi_q      <= wi_q + WIW'(1);
          gw_q      <= w_glast ? '0 : gw_q + GWW'(1);
          iss_all_q <= w_last;
          gi_done_q <= w_glast;
        end else if (mv_last) gi_done_q <= 1'b0;
        if (mv_last && iss_all_q) hph_q <= 1'b0;
      end
      rv_q <= rd_go;
      // pack register
      if (rv_q && rgl_q) begin
        pk_full_q <= 1'b1;
        ch_q      <= '0;
      end else if (mv) begin
        if (mv_last) pk_full_q <= 1'b0;
        ch_q <= ch_q + CHW'(1);
      end
      // output register
      if (mv || mvs)        ob_v_q <= 1'b1;
      else if (wd_ready_i)  ob_v_q <= 1'b0;
    end

  // address pointers
  always_ff @(posedge clk)
    if (start_i) begin
      hp_q <= out_addr_i;
      sp_q <= stat_addr_i;
    end else if (pop) begin
      hp_q <= hp_q + ob_stride;
      sp_q <= sp_q + AW'(8);
    end

  // read port
  assign hd_re_o    = rd_go;
  assign hd_raddr_o = HAW'(32'(hd.half) * NB * D + 32'(wi_q));
  assign un_a_o     = CW'(32'(wi_q) / D);
  assign hd_free_o  = pop;

  always_ff @(posedge clk)
    if (rd_go) begin
      rgl_q <= w_glast;
      rcc_q <= CCW'((32'(gw_q) / D) % CPB);
      rb_q  <= BW'(32'(gw_q) % D);
    end

  // ================================================================================================
  // datapath: word -> natural column bits -> pk -> output beat
  // ================================================================================================
  logic [PKW-1:0] pk_q;
  logic [63:0]    ob_q;

  if (P == Z) begin : g_rot
    logic [Z-1:0] colw;            // arriving word in natural order within its column
    cyc_shift #(.N(Z), .W(1), .SRC2(1'b0), .PIPE(0)) u_unrot (
      .clk, .rst_n, .valid_i (rv_q), .d_i (hd_rdata_i), .d2_i ('0), .sel2_i (1'b0), .sh_i (un_sh_i),
      .valid_o (), .q_o (colw));
    always_ff @(posedge clk)
      if (rd_go && gw_q == '0 && CPB > 1) pk_q <= '0;          // zero-fill a partial group (Z < 64)
      else if (rv_q) pk_q[32'(rcc_q) * Z +: Z] <= colw;
  end else begin : g_strided
    always_ff @(posedge clk)
      if (rd_go && gw_q == '0 && CPB > 1) pk_q <= '0;
      else if (rv_q)
        for (int u = 0; u < P; u++) pk_q[32'(rcc_q) * Z + 32'(rb_q) + D * u] <= hd_rdata_i[u];
  end

  always_ff @(posedge clk)
    if (mv)       ob_q <= pk_q[32'(ch_q) * 64 +: 64];
    else if (mvs) ob_q <= {8'd0, 24'(hd.hchg), 5'd0, 11'(hd.nunsat), 8'd0, hd.sat, hd.ok, 6'(hd.iters)};

  assign wd_valid_o = ob_v_q;
  assign wd_data_o  = ob_q;

  // ================================================================================================
  // done: one per codeword, with the done of its last command
  // ================================================================================================
  logic dcnt_q;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) dcnt_q <= 1'b0;
    else if (wr_done_i && out_en_i && stat_en_i) dcnt_q <= !dcnt_q;
  assign done_o = (out_en_i && stat_en_i) ? (wr_done_i && dcnt_q)
                : (out_en_i || stat_en_i) ? wr_done_i
                :                           pop;

`ifndef SYNTHESIS
  // commands accepted and not yet answered by wr_done_i
  int n_cmd_open;
  always @(posedge clk or negedge rst_n)
    if (!rst_n) n_cmd_open <= 0;
    else begin
      n_cmd_open <= n_cmd_open + int'(cmd_hs) - int'(wr_done_i);
      if (wr_done_i && n_cmd_open == 0 && !cmd_hs)
        $error("OP_DONE out_pack %m: wr_done_i with no command open");
      if (cw_done_i && rq_n_q == 2'd2 && !pop)
        $error("OP_OVF out_pack %m: cw_done_i with a full record FIFO");
      if (start_i && (rq_n_q != 2'd0 || n_cmd_open != 0))
        $error("OP_START out_pack %m: start_i while busy");
    end
`endif

endmodule
