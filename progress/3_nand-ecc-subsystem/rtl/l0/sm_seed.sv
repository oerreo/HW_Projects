// sm_seed: generator seeding rng_seed(seed, stream) of the golden model (model/src/rng.c), digit-serial (L0),
// docs/spec/fer_arch.md 2.1; numeric.md 2. Used by dp_gen (FER loop data PRNG, N4-13).
//
//   x = seed ^ (stream * C0); twice: x += GOLD; z = x; z = (z ^ z >> 30) * C1; z = (z ^ z >> 27) * C2; out = z ^ z >> 31
//   -> a, b; state {s[3], s[2], s[1], s[0]} = {b[63:32], b[31:0], a[63:32], a[31:0]} = st_o (xo_gen / chan_emu format)
// All products are mod 2^64. The five constant multiplies share one multiplier: per cycle one DW-bit digit of the
// multiplicand (op_q, shifted right by DW) times the constant (cs_q, shifted left by DW) is added to the accumulator;
// a multiply takes ND = 64 / DW cycles. Phases ph 0..4 = the five multiplies (C0, C1, C2, C1, C2).
// rng_seed's "all-zero state -> s[0] = 0x9E3779B9" branch is not implemented: a = mix(x + GOLD) and b = mix(x + 2 GOLD)
// with the bijective splitmix64 mixer, so a = b = 0 would need GOLD = 0 (unreachable, fer_arch.md 2.1).
//
// Interface:
//   start_i (pulse, accepted in any state; restarts a running computation): seed_i and stream_i are sampled
//   done_o  1-cycle pulse LATENCY = 5 * ND + 1 cycles after start_i; st_o holds the result from done_o until the next
//           start_i (datapath register)
//   abort_i drops a running computation (no done_o); start_i in the same cycle wins
//   busy_o  a computation is running (start_i cycle excluded, done_o cycle excluded)
// Reset: control (run flag, phase, digit counter, done). Datapath (op, cs, acc, x, a, st) enable only.
// Simulation-only check (tag first): SM_X X on start_i / abort_i after reset.
module sm_seed #(
  parameter int DW = 16                         // multiplier digit width: 1, 2, 4, 8, 16, 32 or 64
) (
  input  logic         clk,
  input  logic         rst_n,
  input  logic         start_i,
  input  logic [63:0]  seed_i,
  input  logic [63:0]  stream_i,
  input  logic         abort_i,
  output logic         busy_o,
  output logic         done_o,
  output logic [127:0] st_o
);
  localparam int ND      = (DW >= 1 && DW <= 64) ? 64 / DW : 1;   // digits per multiply
  localparam int KW      = (ND > 1) ? $clog2(ND) : 1;
  localparam int LATENCY = 5 * ND + 1;

  if (!(DW == 1 || DW == 2 || DW == 4 || DW == 8 || DW == 16 || DW == 32 || DW == 64))
    $error("sm_seed: DW=%0d must be 1, 2, 4, 8, 16, 32 or 64", DW);

  localparam logic [63:0] C0   = 64'hD1B54A32D192ED03;   // stream multiplier (rng_seed)
  localparam logic [63:0] C1   = 64'hBF58476D1CE4E5B9;   // splitmix64
  localparam logic [63:0] C2   = 64'h94D049BB133111EB;
  localparam logic [63:0] GOLD = 64'h9E3779B97F4A7C15;

  logic         run_q, done_q;
  logic [2:0]   ph_q;
  logic [KW-1:0] k_q;
  logic [63:0]  op_q, cs_q, acc_q, x_q, a_q;
  logic [127:0] st_q;

  // one digit step and the product at the last digit
  logic [63:0] acc_n, x1, x2, a_n;
  logic        last;
  assign acc_n = acc_q + 64'(op_q[DW-1:0] * cs_q);
  assign last  = (k_q == KW'(ND - 1));
  assign x1    = (x_q ^ acc_n) + GOLD;                  // phase 0 result: x = seed ^ stream * C0, first increment
  assign x2    = x_q + GOLD;                            // second increment
  assign a_n   = acc_n ^ (acc_n >> 31);

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      run_q  <= 1'b0;
      done_q <= 1'b0;
      ph_q   <= '0;
      k_q    <= '0;
    end else begin
      done_q <= 1'b0;
      if (start_i) begin
        run_q <= 1'b1;
        ph_q  <= '0;
        k_q   <= '0;
      end else if (abort_i) run_q <= 1'b0;
      else if (run_q) begin
        k_q <= last ? '0 : k_q + KW'(1);
        if (last) begin
          if (ph_q == 3'd4) begin
            run_q  <= 1'b0;
            done_q <= 1'b1;
          end else ph_q <= ph_q + 3'd1;
        end
      end
    end

  // datapath
  always_ff @(posedge clk)
    if (start_i) begin
      op_q  <= stream_i;
      cs_q  <= C0;
      acc_q <= '0;
      x_q   <= seed_i;
    end else if (run_q && !abort_i) begin
      if (!last) begin
        op_q  <= op_q >> DW;
        cs_q  <= cs_q << DW;
        acc_q <= acc_n;
      end else begin
        acc_q <= '0;
        unique case (ph_q)
          3'd0: begin x_q <= x1; op_q <= x1 ^ (x1 >> 30); cs_q <= C1; end
          3'd1: begin op_q <= acc_n ^ (acc_n >> 27); cs_q <= C2; end
          3'd2: begin a_q <= a_n; x_q <= x2; op_q <= x2 ^ (x2 >> 30); cs_q <= C1; end
          3'd3: begin op_q <= acc_n ^ (acc_n >> 27); cs_q <= C2; end
          default: st_q <= {a_n, a_q};                  // {b, a}
        endcase
      end
    end

  assign busy_o = run_q;
  assign done_o = done_q;
  assign st_o   = st_q;

`ifndef SYNTHESIS
  always @(posedge clk)
    if (rst_n === 1'b1 && ($isunknown(start_i) || $isunknown(abort_i)))
      $error("SM_X sm_seed %m: X on start_i / abort_i");
`endif
endmodule
