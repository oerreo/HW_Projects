// ldpc_enc_core: IP3 QC-LDPC dual-diagonal encoder, stream core (L2), docs/spec/ip3_arch.md 3, 4;
// code.md 2.3, numeric.md 6. Golden: enc_qc (gd_encode). No AXI: the DDR batch top (ldpc_enc_top) and the FER loop
// (later) both use this valid/ready interface.
//
// Stream format (the bit order of the DDR images, ip1_arch.md 8.3): bit j of a vector = bit j % 64 of beat j / 64.
//   input   KB = K / 64 beats per codeword: the information bits u (K must be a multiple of 64)
//   output  NOB = KB + NPB beats per codeword: the codeword [u | p0 | p1 .. p_{MB-1}]; the KB information beats are
//           the input beats passed through unchanged, then NPB = ceil(MB * Z / 64) parity beats (bits beyond the
//           codeword in the last beat are 0). out_last_o marks the last beat of a codeword.
// Codewords follow each other without any framing signal: the core counts KB input beats per codeword. A caller
// that stops in the middle of a codeword leaves the core waiting for the rest (no abort; reset clears it).
//
// Structure: column assembly -> enc_acc (row sums lam, parity network) ; output FIFO (sync_fifo, OFD entries).
//   Z >= 64  a column is BPC = Z / 64 beats; the earlier beats wait in a staging register, the column goes to the
//            column register with its last beat (1 beat per cycle)
//   Z < 64   a beat holds G = 64 / Z columns: column 0 goes to the column register with the beat, columns 1 .. G-1
//            from the beat register in the next G - 1 cycles; the next beat is taken after that (G cycles per beat)
//   The column register feeds enc_acc from the next cycle; it holds until the next column (>= BPC cycles later),
//   which covers the RG cycles enc_acc needs per column (RG <= BPC).
// States: IN (take information beats; every taken beat is also pushed into the output FIFO) -> after the KB-th beat
// WAIT (until enc_acc has updated the last row group of column NI-1, its last_o) -> PAR (push the NPB parity beats, beat b = enc_acc p_o bits
// [64 b +: 64]; enc_acc keeps the sums until the next codeword's column 0, which cannot come before IN) -> IN.
// in_ready_o = IN and FIFO not full (and, Z < 64, no columns of the previous beat left): registered state only.
// Cycles per codeword with in_valid_i and out_ready_i always 1 [ip3_arch.md 4.3]: KB * G + RG + NPB (G = 1 for
// Z >= 64): m128 (RG 2) 128 + 2 + 16 = 146 (RG 1: 145), s32 64 + 1 + 4 = 69, t8 8 + 1 + 1 = 10.
// Latency input beat -> out_valid_o: 1.
// Reset: control registers (state, counters, valid bits, FIFO pointers). Staging, beat and column registers are
// datapath (enable only), meaningful with their valid / state.
// Simulation-only check (tag first): ENC_X X on in_valid_i or out_ready_i after reset.
module ldpc_enc_core
  import ldpc_code_pkg::*;
#(
  parameter  int OFD = 2,                               // output FIFO entries (>= 2: 1 beat per cycle)
  // enc_acc row groups (cycles per column, ip3_arch.md 3.2): Z / 64 when Z >= 128 (a column takes Z / 64 beats, so
  // MB / RG shifters keep up), else 1. Legal: 1, or (Z >= 128) a divisor of MB that is <= Z / 64.
  parameter  int RG  = (ldpc_code_pkg::Z >= 128 && ldpc_code_pkg::MB % (ldpc_code_pkg::Z / 64) == 0)
                       ? ldpc_code_pkg::Z / 64 : 1
) (
  input  logic        clk,
  input  logic        rst_n,
  // information beats
  input  logic        in_valid_i,
  output logic        in_ready_o,
  input  logic [63:0] in_data_i,
  // codeword beats
  output logic        out_valid_o,
  input  logic        out_ready_i,
  output logic [63:0] out_data_o,
  output logic        out_last_o
);
  localparam int NI  = NB - MB;
  localparam int CCW = (NI > 1) ? $clog2(NI) : 1;
  localparam int KB  = K / 64;                          // information beats per codeword
  localparam int PW  = MB * Z;                          // parity bits
  localparam int NPB = (PW + 63) / 64;                  // parity beats per codeword
  localparam int G   = (Z < 64) ? 64 / Z : 1;           // columns per beat (Z < 64)
  localparam int BPC = (Z >= 64) ? Z / 64 : 1;          // beats per column (Z >= 64)
  localparam int IBW = $clog2(KB + 1);
  localparam int PBW = (NPB > 1) ? $clog2(NPB) : 1;
  localparam int BCW = (BPC > 1) ? $clog2(BPC) : 1;
  localparam int GW  = (G > 1) ? $clog2(G) : 1;
  localparam int LATENCY = 1;                           // input beat -> output beat (FIFO)

  if (K % 64 != 0) $error("ldpc_enc_core: K=%0d must be a multiple of 64", K);
  if (Z < 2 || (1 << LZ) != Z) $error("ldpc_enc_core: Z=%0d must be a power of two >= 2", Z);
  if (OFD < 2) $error("ldpc_enc_core: OFD=%0d must be >= 2", OFD);
  if (RG < 1 || RG > BPC || MB % RG != 0)
    $error("ldpc_enc_core: RG=%0d must divide MB=%0d and be <= max(1, Z/64)=%0d", RG, MB, BPC);

  typedef enum logic [1:0] {S_IN = 2'd0, S_WAIT = 2'd1, S_PAR = 2'd2} st_e;
  st_e            st_q;
  logic [IBW-1:0] ib_q;      // information beats taken in this codeword
  logic [CCW-1:0] cc_q;      // index of the next column
  logic [PBW-1:0] pb_q;      // parity beat
  logic           col_v_q;
  logic [CCW-1:0] col_c_q;
  logic [Z-1:0]   col_q;
  logic           f_in_ready, f_valid, in_hs, last_col, par_push;
  logic [MB*Z-1:0] p;

  assign in_hs    = in_valid_i && in_ready_o;
  assign par_push = st_q == S_PAR && f_in_ready;

  // ---------------- column assembly ----------------
  logic           col_go;    // a column goes to the column register at this edge
  logic [Z-1:0]   col_d;
  logic           asm_free;  // the assembly can take a beat
  if (Z >= 64) begin : g_wide
    logic [BCW-1:0] bc_q;
    logic [Z-1:0]   cat;
    if (BPC > 1) begin : g_stage
      logic [Z-65:0] stage_q;
      always_ff @(posedge clk)
        if (in_hs && int'(bc_q) != BPC - 1) stage_q[int'(bc_q)*64 +: 64] <= in_data_i;
      assign cat = {in_data_i, stage_q};
      always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) bc_q <= '0;
        else if (in_hs) bc_q <= (int'(bc_q) == BPC - 1) ? '0 : bc_q + 1'b1;
    end else begin : g_one
      assign cat  = in_data_i;
      assign bc_q = '0;
    end
    assign col_go   = in_hs && int'(bc_q) == BPC - 1;
    assign col_d    = cat;
    assign asm_free = 1'b1;
  end else begin : g_narrow
    logic          bv_q;
    logic [GW-1:0] g_q;
    logic [63:0]   bq_q;
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) begin
        bv_q <= 1'b0;
        g_q  <= '0;
      end else if (in_hs) begin
        bv_q <= 1'b1;
        g_q  <= GW'(1);
      end else if (bv_q) begin
        if (int'(g_q) == G - 1) bv_q <= 1'b0;
        g_q <= g_q + 1'b1;
      end
    always_ff @(posedge clk)
      if (in_hs) bq_q <= in_data_i;
    assign col_go   = in_hs || bv_q;
    assign col_d    = in_hs ? in_data_i[Z-1:0] : bq_q[int'(g_q)*Z +: Z];
    assign asm_free = !bv_q;
  end

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      col_v_q <= 1'b0;
      cc_q    <= '0;
    end else begin
      col_v_q <= col_go;
      if (col_go) cc_q <= (int'(cc_q) == NI - 1) ? '0 : cc_q + 1'b1;
    end
  always_ff @(posedge clk)
    if (col_go) begin
      col_q   <= col_d;
      col_c_q <= cc_q;
    end

  // ---------------- state ----------------
  assign in_ready_o = st_q == S_IN && f_in_ready && asm_free;

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      st_q <= S_IN;
      ib_q <= '0;
      pb_q <= '0;
    end else begin
      case (st_q)
        S_IN:
          if (in_hs) begin
            if (int'(ib_q) == KB - 1) begin
              ib_q <= '0;
              st_q <= S_WAIT;
            end else ib_q <= ib_q + 1'b1;
          end
        S_WAIT:
          if (last_col) st_q <= S_PAR;
        default:   // S_PAR
          if (par_push) begin
            if (int'(pb_q) == NPB - 1) begin
              pb_q <= '0;
              st_q <= S_IN;
            end else pb_q <= pb_q + 1'b1;
          end
      endcase
    end

  // ---------------- accumulator ----------------
  enc_acc #(.RG(RG)) u_acc (.clk, .rst_n, .col_v_i (col_v_q), .col_c_i (col_c_q), .col_i (col_q), .last_o (last_col),
                            .p_o (p));

  // parity beat b = p bits [64 b +: 64], zero beyond the codeword
  logic [NPB*64-1:0] p_pad;
  logic [63:0]       pbeat;
  assign p_pad = (NPB * 64)'(p);
  assign pbeat = p_pad[int'(pb_q)*64 +: 64];

  // ---------------- output FIFO ----------------
  logic        f_push, f_last;
  logic [64:0] f_out;
  assign f_push = in_hs || st_q == S_PAR;
  sync_fifo #(.W(65), .DEPTH(OFD)) u_of (
    .clk, .rst_n,
    .in_valid_i (f_push), .in_ready_o (f_in_ready),
    .in_data_i (st_q == S_PAR ? {int'(pb_q) == NPB - 1, pbeat} : {1'b0, in_data_i}),
    .out_valid_o (f_valid), .out_ready_i (out_ready_i), .out_data_o (f_out), .level_o ());
  assign out_valid_o = f_valid;
  assign {f_last, out_data_o} = f_out;
  assign out_last_o = f_last;

`ifndef SYNTHESIS
  always @(posedge clk)
    if (rst_n === 1'b1 && ($isunknown(in_valid_i) || $isunknown(out_ready_i)))
      $error("ENC_X ldpc_enc_core %m: in_valid_i=%b out_ready_i=%b", in_valid_i, out_ready_i);
`endif

endmodule
