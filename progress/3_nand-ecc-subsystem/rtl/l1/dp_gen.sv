// dp_gen: FER loop data PRNG (L1), docs/spec/fer_arch.md 2.2; numeric.md 2 (the frame of model/tools/fer.c and
// g_frame: rng_seed(seed, stream), then ceil(K / 32) message words, bit j of a word = message bit 32 w + j).
//
// Frames f = 0 .. nfr-1 of one run use (seed, stream f0 + f). Per frame:
//   state    the generator state after the message (= the state at the first channel cell, gd_rng_state(seed,
//            stream, zero ? 0 : K / 32)) on s_* (128 bit, {s[3], s[2], s[1], s[0]}, the chan_emu_core state channel)
//   message  KB = K / 64 beats on m_*: beat b = {word 2b+1, word 2b} (bit j of the beat = message bit 64 b + j, the
//            input format of ldpc_enc_core); zero_i: all-zero beats and the generator does not advance (zero_cw)
// Order: the state of frame f leaves before the first beat of frame f, and may leave while frame f - 1's message is
// still going out. chan_emu_core takes at most one input beat of a frame before it has the frame's state, so a state
// sent after its message would deadlock (message -> encoder -> channel emulator -> state; found in N4-13 simulation),
// and a state sent only after the previous message would leave the channel emulator idle between frames.
// Structure, three stages:
//   seed  sm_seed (digit-serial rng_seed). A frame starts (fc_q + 1) when the seed stage is free and a frame is left
//         (fc_q < nfr, stop_i = 0); the result waits in sm_seed until stage A takes it; the next seed starts in that
//         cycle.
//   A     state stage: xa_q (xoshiro128** state) and sa_q (copy of the seeded state). A_IDLE -(take)-> A_SKIP (KB
//         cycles, xa_q two steps per cycle, no output; skipped when zero) -> A_ST (s_* valid) -> A_RDY (sa_q waits
//         for stage B) -> A_IDLE when B takes it.
//   B     message stage: xb_q. B_IDLE -(A_RDY: xb_q <- sa_q)-> B_MSG (KB beats, two steps per accepted beat) -> B_IDLE.
// Every started frame is completed (state and message). Frame spacing with m_ready_i = s_ready_i = 1 [fer_arch.md
// 2.2]: max(sm_seed LATENCY + 1, KB + 3); start_i -> first state LATENCY + KB + 3, first beat LATENCY + KB + 5 (zero:
// without the KB skip cycles).
//
// Interface:
//   start_i   pulse (idle or not): samples seed_i, f0_i, nfr_i, zero_i; drops anything in progress (like abort_i)
//   stop_i    level: no new frame starts (frames already started finish)
//   abort_i   pulse: back to idle at once, outputs dropped (the loop's reference generator at the end of a run)
//   m_valid_o / m_ready_i / m_data_o   valid/ready, valid and data from registers only
//   s_valid_o / s_ready_i / s_data_o   valid/ready, valid and data from registers only
//   fin_o     no frame in progress and none will start (fc_q = nfr or stop_i): all started frames have left
//   busy_o    !fin_o (after a start; 0 after reset and abort)
// Reset: control (stage states, counters, the seed-result flag). Generator states, seed, stream and limits are
// datapath (enable only; meaningful after start_i).
// Simulation-only checks (tag first): DG_X X on start_i / stop_i / abort_i / m_ready_i / s_ready_i after reset.
module dp_gen #(
  parameter  int K  = ldpc_code_pkg::K,         // message bits per frame (multiple of 64)
  parameter  int DW = 16                        // sm_seed digit width
) (
  input  logic         clk,
  input  logic         rst_n,
  input  logic         start_i,
  input  logic [63:0]  seed_i,
  input  logic [63:0]  f0_i,
  input  logic [31:0]  nfr_i,
  input  logic         zero_i,
  input  logic         stop_i,
  input  logic         abort_i,
  output logic         m_valid_o,
  input  logic         m_ready_i,
  output logic [63:0]  m_data_o,
  output logic         s_valid_o,
  input  logic         s_ready_i,
  output logic [127:0] s_data_o,
  output logic         fin_o,
  output logic         busy_o
);
  localparam int KB  = K / 64;                  // message beats per frame
  localparam int BCW = (KB > 1) ? $clog2(KB) : 1;

  if (K < 64 || K % 64 != 0) $error("dp_gen: K=%0d must be a positive multiple of 64", K);

  // one xoshiro128 linear step (rng.h rng_next without the output) and the output scrambler
  function automatic logic [127:0] step(logic [127:0] s);
    logic [31:0] s0, s1, s2, s3, t;
    {s3, s2, s1, s0} = s;
    t  = s1 << 9;
    s2 = s2 ^ s0;
    s3 = s3 ^ s1;
    s1 = s1 ^ s2;
    s0 = s0 ^ s3;
    s2 = s2 ^ t;
    s3 = {s3[20:0], s3[31:21]};
    return {s3, s2, s1, s0};
  endfunction
  function automatic logic [31:0] scr(logic [31:0] s1);
    logic [31:0] a, b;
    a = s1 + {s1[29:0], 2'b00};          // s1 * 5
    b = {a[24:0], a[31:25]};             // rotl 7
    return b + {b[28:0], 3'b000};        // * 9
  endfunction

  typedef enum logic [1:0] {A_IDLE, A_SKIP, A_ST, A_RDY} ast_t;

  logic           run_q, sr_q, zero_q, bm_q;   // bm_q: stage B in B_MSG
  ast_t           as_q;
  logic [31:0]    fc_q, nfr_q;
  logic [63:0]    seed_q, sm_q;
  logic [BCW-1:0] ac_q, bc_q;
  logic [127:0]   xa_q, sa_q, xb_q, xa1, xb1;

  // ---- seed stage
  logic sd_busy, sd_done, sd_go, take, hand, m_hs, s_hs, more;
  logic [127:0] sd_st;
  assign more  = run_q && !stop_i && (fc_q != nfr_q);
  // the next seed may start in the cycle its predecessor's result is taken (sm_seed keeps st_o until its next done)
  assign take  = (as_q == A_IDLE) && sr_q;
  assign sd_go = more && !sd_busy && !sd_done && (!sr_q || take) && !start_i && !abort_i;
  assign hand  = (as_q == A_RDY) && !bm_q;     // stage B takes the seeded state of the frame

  sm_seed #(.DW(DW)) u_seed (
    .clk, .rst_n, .start_i (sd_go), .seed_i (seed_q), .stream_i (sm_q), .abort_i (start_i || abort_i),
    .busy_o (sd_busy), .done_o (sd_done), .st_o (sd_st));

  assign s_hs = (as_q == A_ST) && s_ready_i;
  assign m_hs = bm_q && m_ready_i;

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      run_q <= 1'b0;
      sr_q  <= 1'b0;
      as_q  <= A_IDLE;
      bm_q  <= 1'b0;
      fc_q  <= '0;
      ac_q  <= '0;
      bc_q  <= '0;
    end else if (start_i || abort_i) begin
      run_q <= start_i;
      sr_q  <= 1'b0;
      as_q  <= A_IDLE;
      bm_q  <= 1'b0;
      fc_q  <= '0;
      ac_q  <= '0;
      bc_q  <= '0;
    end else begin
      if (sd_go) fc_q <= fc_q + 32'd1;
      if (sd_done) sr_q <= 1'b1;
      else if (take) sr_q <= 1'b0;
      // stage A
      unique case (as_q)
        A_IDLE: if (take) as_q <= zero_q ? A_ST : A_SKIP;
        A_SKIP: begin
                  ac_q <= (int'(ac_q) == KB - 1) ? '0 : ac_q + BCW'(1);
                  if (int'(ac_q) == KB - 1) as_q <= A_ST;
                end
        A_ST:   if (s_hs) as_q <= A_RDY;
        default: if (hand) as_q <= A_IDLE;
      endcase
      // stage B
      if (hand) bm_q <= 1'b1;
      else if (m_hs) begin
        bc_q <= (int'(bc_q) == KB - 1) ? '0 : bc_q + BCW'(1);
        if (int'(bc_q) == KB - 1) bm_q <= 1'b0;
      end
    end

  // ---- datapath
  assign xa1 = step(xa_q);
  assign xb1 = step(xb_q);
  always_ff @(posedge clk) begin
    if (start_i) begin
      seed_q <= seed_i;
      sm_q   <= f0_i;
      nfr_q  <= nfr_i;
      zero_q <= zero_i;
    end else if (sd_go) sm_q <= sm_q + 64'd1;
    if (take) begin
      xa_q <= sd_st;
      sa_q <= sd_st;
    end else if (as_q == A_SKIP) xa_q <= step(xa1);
    if (hand) xb_q <= sa_q;
    else if (m_hs && !zero_q) xb_q <= step(xb1);
  end

  assign m_valid_o = bm_q;
  assign m_data_o  = zero_q ? 64'd0 : {scr(xb1[63:32]), scr(xb_q[63:32])};
  assign s_valid_o = as_q == A_ST;
  assign s_data_o  = xa_q;
  assign fin_o     = !(run_q && (!stop_i && fc_q != nfr_q || sd_busy || sd_done || sr_q || as_q != A_IDLE || bm_q));
  assign busy_o    = !fin_o;

`ifndef SYNTHESIS
  always @(posedge clk)
    if (rst_n === 1'b1 && ($isunknown(start_i) || $isunknown(stop_i) || $isunknown(abort_i) ||
                           $isunknown(m_ready_i) || $isunknown(s_ready_i)))
      $error("DG_X dp_gen %m: X on a control input");
`endif
endmodule
