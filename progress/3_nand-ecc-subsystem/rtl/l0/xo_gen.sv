// xo_gen: xoshiro128** word generator, NW consecutive words of one sequential stream per advance (L0),
// docs/spec/ip5_arch.md 3.1; numeric.md 2 (golden rng_next, model/src/rng.h). IP5 chan_emu: NW = 2 G (two words per
// cell, G cells per cycle) so that the PL consumes the frame stream in exactly the order of the C golden g_frame.
//
//   state s = {s[3], s[2], s[1], s[0]} = st_i / ld_st_i [32 k +: 32] = s[k] (rng_t.s)
//   one step (rng_next): out = rotl(s[1] * 5, 7) * 9; t = s[1] << 9; s2 ^= s0; s3 ^= s1; s1 ^= s2; s0 ^= s3;
//                        s2 ^= t; s3 = rotl(s3, 11)
//
// Interface (one advance per cycle at most):
//   base     = ld_i ? ld_st_i : st_q                      (the state of the first word of this advance)
//   adv_i    the NW words of base (word t = output of step t from base, t = 0 .. NW-1) appear on w_o with wv_o
//            exactly LATENCY cycles later (w_o[32 t +: 32] = word t); st_q <= state after NW steps
//   ld_i without adv_i: st_q <= ld_st_i (load only, no words)
//   neither: st_q holds. w_o holds its value until the next advance reaches the output.
//
// Structure (ip5_arch.md 3.1):
//   recurrence  st_q <= J * base over GF(2): J = (one step)^NW as a 128 x 128 bit matrix computed at elaboration by
//               the constant function jmat (the step on the 128 unit vectors); every next-state bit is one balanced
//               XOR reduction (^(base & J[i])), so the feedback path is a flat XOR tree, not an NW-step chain
//   words       pipeline of NST = NW / WPS stages: stage k takes its input state (stage 0: base, combinational) and
//               steps WPS times, registering the WPS values of s[1] and the state after them; the s[1] values of
//               earlier stages travel along (aligned output); a last stage applies the scrambler rotl(s1 * 5, 7) * 9
//               (constant multiplies = shift + add) to all NW values
//   LATENCY = NST + 1. WPS (steps per stage) trades register count against the XOR chain depth of a stage.
// Reset: control (wv pipeline valid bits). st_q and the pipeline data are datapath (enable only); st_q is meaningful
// after the first ld_i (the generator has no default state: the caller loads every frame).
// Simulation-only checks (tag first): XO_X X on ld_i / adv_i after reset; XO_NOLD advance before any load.
module xo_gen #(
  parameter int NW  = 20,                       // words per advance (>= 1)
  parameter int WPS = 4                         // steps (words) per pipeline stage, divides NW
) (
  input  logic             clk,
  input  logic             rst_n,
  input  logic             ld_i,
  input  logic [127:0]     ld_st_i,
  input  logic             adv_i,
  output logic             wv_o,
  output logic [NW*32-1:0] w_o
);
  localparam int NST     = (WPS >= 1) ? NW / WPS : 1;
  localparam int LATENCY = NST + 1;

  if (NW < 1) $error("xo_gen: NW=%0d must be >= 1", NW);
  if (WPS < 1 || WPS > NW || NW % WPS != 0) $error("xo_gen: WPS=%0d must divide NW=%0d", WPS, NW);

  // one xoshiro128 linear step (no output)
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

  // J = step^n: row i = mask of the base bits whose XOR is bit i of the state after n steps
  typedef logic [127:0][127:0] mat_t;
  function automatic mat_t jmat(int n);
    mat_t m;
    for (int c = 0; c < 128; c++) begin
      logic [127:0] v;
      v = '0;
      v[c] = 1'b1;
      for (int k = 0; k < n; k++) v = step(v);
      for (int r = 0; r < 128; r++) m[r][c] = v[r];
    end
    return m;
  endfunction
  localparam mat_t J = jmat(NW);

  function automatic logic [31:0] scr(logic [31:0] s1);
    logic [31:0] a, b;
    a = s1 + {s1[29:0], 2'b00};          // s1 * 5
    b = {a[24:0], a[31:25]};             // rotl 7
    return b + {b[28:0], 3'b000};        // * 9
  endfunction

  logic [127:0] st_q, base, nxt;
  assign base = ld_i ? ld_st_i : st_q;
  always_comb
    for (int i = 0; i < 128; i++) nxt[i] = ^(base & J[i]);

  always_ff @(posedge clk)
    if (adv_i) st_q <= nxt;
    else if (ld_i) st_q <= ld_st_i;

  // ---------------- word pipeline ----------------
  logic [NST:1]     v_q;                         // v_q[k]: stage k-1 register holds an advance
  logic [NST:0]     ven;                         // ven[k]: stage k computes an advance this cycle
  logic [127:0]     sx_q [NST];                  // state after the steps of stages 0 .. k
  logic [NW*32-1:0] s1_q [NST];                  // s[1] values of steps 0 .. (k + 1) WPS - 1 (higher words unused)
  logic [NW*32-1:0] w_q;

  assign ven = {v_q, adv_i};
  for (genvar k = 0; k < NST; k++) begin : g_st
    logic [127:0]      sin, sc;
    logic [WPS*32-1:0] s1v;
    assign sin = (k == 0) ? base : sx_q[(k > 0) ? k - 1 : 0];
    always_comb begin
      sc = sin;
      for (int t = 0; t < WPS; t++) begin
        s1v[32 * t +: 32] = sc[63:32];
        sc = step(sc);
      end
    end
    if (k == 0) begin : g_first
      always_ff @(posedge clk)
        if (ven[k]) begin
          sx_q[k] <= sc;
          s1_q[k][0 +: WPS * 32] <= s1v;
        end
    end else begin : g_next
      always_ff @(posedge clk)
        if (ven[k]) begin
          sx_q[k] <= sc;
          s1_q[k][0 +: k * WPS * 32] <= s1_q[k - 1][0 +: k * WPS * 32];
          s1_q[k][k * WPS * 32 +: WPS * 32] <= s1v;
        end
    end
  end

  logic wv_q;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      v_q  <= '0;
      wv_q <= 1'b0;
    end else begin
      v_q  <= ven[NST-1:0];
      wv_q <= ven[NST];
    end
  always_ff @(posedge clk)
    if (ven[NST])
      for (int t = 0; t < NW; t++) w_q[32 * t +: 32] <= scr(s1_q[NST - 1][32 * t +: 32]);

  assign wv_o = wv_q;
  assign w_o  = w_q;

`ifndef SYNTHESIS
  bit loaded = 1'b0;
  always @(posedge clk) begin
    if (rst_n === 1'b1) begin
      if ($isunknown(ld_i) || $isunknown(adv_i)) $error("XO_X xo_gen %m: ld_i=%b adv_i=%b", ld_i, adv_i);
      else if (adv_i && !ld_i && !loaded) $error("XO_NOLD xo_gen %m: advance before the first load");
      if (ld_i === 1'b1) loaded = 1'b1;
    end
  end
`endif

endmodule
