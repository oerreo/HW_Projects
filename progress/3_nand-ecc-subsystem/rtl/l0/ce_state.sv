// ce_state: state of a cell from its codeword bit and first random word (L0, combinational), docs/spec/ip5_arch.md 3.2;
// numeric.md 3.2 (golden g_ch_state, model/src/sense.c chan_sample):
//   s = state_of[bit][ob ? r1 >> (32 - ob) : 0]
// Only the top two bits of r1 matter (ob <= 2): r1_top_i = r1[31:30].
//   ob_i   other-page bits 0 (SLC-like: one state per bit value), 1 (MLC), 2 (TLC); 3 is reserved and behaves as 2
//   sof_i  state_of table: entry (b, i) = sof_i[3 (4 b + i) +: 3], b = page bit 0/1, i = 0 .. 3 (entries with
//          i >= 2^ob are not used)
// No registers.
module ce_state (
  input  logic        bit_i,
  input  logic [1:0]  r1_top_i,
  input  logic [1:0]  ob_i,
  input  logic [23:0] sof_i,
  output logic [2:0]  s_o
);
  logic [1:0] idx;
  always_comb
    case (ob_i)
      2'd0:    idx = 2'd0;
      2'd1:    idx = {1'b0, r1_top_i[1]};
      default: idx = r1_top_i;
    endcase
  assign s_o = sof_i[3 * {bit_i, idx} +: 3];
endmodule
