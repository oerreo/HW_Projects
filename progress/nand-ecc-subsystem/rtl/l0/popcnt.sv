// popcnt: population count of an N-bit vector (docs/spec/hierarchy.md 3.2). Golden: integer popcount.
//
//   cnt_o = number of ones in x_i,   width CW = clog2(N + 1)
//
// Pipeline (PIPE, LATENCY = PIPE):
//   PIPE 0  combinational, valid_o = valid_i
//   PIPE 1  output register
//   PIPE 2  the two halves (bits [NL-1:0] and [N-1:NL], NL = N / 2) are counted and registered, then
//           added into the output register
// No backpressure (fixed latency). Reset: only the valid pipeline; count registers load with their valid
// and are not reset; cnt_o is meaningful only while valid_o is 1.
// Uses: et_unit (hard change count of a written column, unsatisfied check count of the S snapshot).
module popcnt #(
  parameter int N    = 128,
  parameter int PIPE = 1
) (
  input  logic                      clk,
  input  logic                      rst_n,
  input  logic                      valid_i,
  input  logic [N-1:0]              x_i,
  output logic                      valid_o,
  output logic [$clog2(N+1)-1:0]    cnt_o
);
  localparam int CW      = $clog2(N + 1);
  localparam int LATENCY = PIPE;
  localparam int NL      = N / 2;            // lower half (PIPE 2)
  localparam int NH      = N - NL;           // upper half
  localparam int CWL     = $clog2(NL + 1);
  localparam int CWH     = $clog2(NH + 1);

  if (N < 2) $error("popcnt: N=%0d must be >= 2", N);
  if (PIPE < 0 || PIPE > 2) $error("popcnt: PIPE=%0d must be 0..2", PIPE);

  // count of a vector (synthesis builds an adder tree)
  function automatic logic [CW-1:0] cnt_of(input logic [N-1:0] x, input int lo, input int n);
    logic [CW-1:0] c = '0;
    for (int i = 0; i < n; i++) c += CW'(x[lo+i]);
    return c;
  endfunction

  logic          m_v;     // valid and count before the output register
  logic [CW-1:0] m_cnt;
  if (PIPE == 2) begin : g_half
    logic           v_q;
    logic [CWL-1:0] lo_q;
    logic [CWH-1:0] hi_q;
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) v_q <= 1'b0;
      else        v_q <= valid_i;
    always_ff @(posedge clk)
      if (valid_i) begin
        lo_q <= CWL'(cnt_of(x_i, 0, NL));
        hi_q <= CWH'(cnt_of(x_i, NL, NH));
      end
    assign m_v   = v_q;
    assign m_cnt = CW'(lo_q) + CW'(hi_q);
  end else begin : g_full
    assign m_v   = valid_i;
    assign m_cnt = cnt_of(x_i, 0, N);
  end

  if (PIPE >= 1) begin : g_out
    logic          v_q;
    logic [CW-1:0] c_q;
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) v_q <= 1'b0;
      else        v_q <= m_v;
    always_ff @(posedge clk)
      if (m_v) c_q <= m_cnt;
    assign valid_o = v_q;
    assign cnt_o   = c_q;
  end else begin : g_comb
    assign valid_o = m_v;
    assign cnt_o   = m_cnt;
  end

endmodule
