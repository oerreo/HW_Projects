// ce_tmem: sampling table T[s][j] of one lane, split by binary search stage (L0), docs/spec/ip5_arch.md 3.3;
// numeric.md 3.1, 3.2.
//
// The 6-step search (ce_lane) probes, in stage k = 0 .. 5, only grid indices j with j + 1 = an odd multiple of
// 2^(5-k): stage 0 j = 31, stage 1 j = 15, 47, ..., stage 5 the even j. So the 63 entries of a state are stored in six
// memories, memory k holding the 2^k entries of stage k for every state:
//   write (s, j):  tz = trailing zeros of j + 1, k = 5 - tz, m = (j + 1) >> (tz + 1), memory k word {s, m}
//                  (j = 63 has no stage, and s >= NS has no word: such a write is ignored)
//   read port k:   word {s, m} of memory k, m = the k bits of the grid region already decided (MSB first), i.e. the
//                  entry of grid index j = m * 2^(6-k) + 2^(5-k) - 1
// Memories: ram_sdp (registered read, RD_LAT 1, read-first), DEPTH NS * 2^k words of 32 bit (k = 0 .. 5:
// 8, 16, 32, 64, 128, 256 words for NS = 8; 63 x 8 x 32 = 16,128 bit in all). Read port k: re_i[k], raddr {s, m}
// where m is the low k bits of port k's rm (upper bits unused); the word on port k of rd_o the next cycle, held
// until the next read.
// Contents are not reset (the caller loads the table before use).
module ce_tmem #(
  parameter int NS = 8                          // states (power of two, 2 .. 8)
) (
  input  logic               clk,
  input  logic               rst_n,
  // table write port
  input  logic               we_i,
  input  logic [2:0]         ws_i,               // state
  input  logic [5:0]         wj_i,               // grid index 0 .. 62
  input  logic [31:0]        wd_i,
  // read ports, one per stage
  input  logic [5:0]         re_i,
  input  logic [17:0]        rs_i,               // state of port k = [3 k +: 3]
  input  logic [35:0]        rm_i,               // m of port k = [6 k +: 6] (low k bits used)
  output logic [191:0]       rd_o                // word of port k = [32 k +: 32]
);
  localparam int SW = $clog2(NS);
  localparam int LATENCY = 1;

  if (NS < 2 || NS > 8 || (1 << SW) != NS) $error("ce_tmem: NS=%0d must be 2, 4 or 8", NS);

  // write decode
  logic [6:0] j1;
  logic [2:0] tz;
  logic [5:0] wm;
  assign j1 = {1'b0, wj_i} + 7'd1;
  always_comb begin
    tz = 3'd6;
    for (int b = 5; b >= 0; b--) if (j1[b]) tz = 3'(b);
  end
  assign wm = 6'(j1 >> (tz + 3'd1));

  for (genvar k = 0; k < 6; k++) begin : g_m
    localparam int AW = SW + k;
    logic          we;
    logic [AW-1:0] wa, ra;
    assign we = we_i && tz == 3'(5 - k) && (ws_i >> SW) == 3'd0;
    if (k == 0) begin : g_a0
      assign wa = ws_i[SW-1:0];
      assign ra = rs_i[3 * k +: SW];
    end else begin : g_ak
      assign wa = {ws_i[SW-1:0], wm[k-1:0]};
      assign ra = {rs_i[3 * k +: SW], rm_i[6 * k +: k]};
    end
    ram_sdp #(.W(32), .DEPTH(NS << k), .RD_LAT(1)) u_ram (
      .clk, .rst_n, .we_i (we), .waddr_i (wa), .wdata_i (wd_i), .re_i (re_i[k]), .raddr_i (ra), .rdata_o (rd_o[32 * k +: 32]));
  end

`ifndef SYNTHESIS
  always @(posedge clk)
    if (rst_n === 1'b1 && we_i === 1'b1 && (int'(ws_i) >= NS || wj_i == 6'd63))
      $error("CE_TW ce_tmem %m: table write s=%0d j=%0d outside 0..%0d x 0..62 (ignored)", ws_i, wj_i, NS - 1);
`endif

endmodule
