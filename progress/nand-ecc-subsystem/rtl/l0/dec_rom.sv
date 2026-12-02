// dec_rom: schedule ROM of the IP1 decoder (docs/spec/hierarchy.md 3.2, ip1_arch.md 5.1, 6.1, 6.4).
// Contents come from the generated package ldpc_code_pkg (rtl/gen/ldpc_code_pkg_<code>.sv, written by
// model/tools/romgen.py; encoding in model/README.md "ROM 생성기"). Entry e = LAYER_BASE[r] + slot.
//
//   read port   rd_a_i  -> rd_col_o  RD_COL[e]   block column of read slot e
//                          rd_shf_o  RD_SHF[e]   S[r][c] (read from the LLR buffer, or abs storage P < Z)
//                          rd_shr_o  RD_SHR[e]   relative shift (read from APP, rel storage P = Z)
//                          rd_fst_o  RD_FST[e]   1: first layer of the column (iteration 1 reads LLR)
//   write port  wr_a_i  -> wr_col_o  WR_COL[e]   block column of write slot e
//                          wr_rpos_o WR_RPOS[e]  read slot of that column in the layer (Q ring slot, R addr)
//                          wr_noth_o WR_NOTH[e]  number of other layers of the column
//                          wr_ol_o   WR_OL[e][k]  other layer k (ascending), k = 0 .. OTH-1, packed
//                          wr_osh_o  WR_OSH[e][k] syndrome relative shift (S[r2][c] - S[r][c]) mod Z
//   unload port un_a_i  -> un_sh_o   UNL_SH[c]   (Z - S[LAST_L[c]][c]) mod Z
// LATENCY = 1: every output is a register loaded from the address of the previous cycle (synchronous ROM,
// LUT ROM in the FPGA). An address outside the table (rd/wr >= E, un >= NB) gives 0.
// The output registers hold ROM data only (no reset, no enable): after reset they are valid from the first
// clock edge with the address then present.
// Field widths: CW = clog2(NB), LZ (package), IDX_W, NOW = clog2(OTH + 1), LW = clog2(MB) (at least 1 each).
module dec_rom
  import ldpc_code_pkg::*;
#(
  parameter  int IDX_W = ldpc_pkg::IDX_W,
  localparam int EW    = (E > 1) ? $clog2(E) : 1,      // ROM entry address
  localparam int CW    = (NB > 1) ? $clog2(NB) : 1,    // block column
  localparam int NOW   = $clog2(OTH + 1),              // other-layer count
  localparam int LW    = (MB > 1) ? $clog2(MB) : 1     // layer
) (
  input  logic                    clk,
  // read ROM
  input  logic [EW-1:0]           rd_a_i,
  output logic [CW-1:0]           rd_col_o,
  output logic [LZ-1:0]           rd_shf_o,
  output logic [LZ-1:0]           rd_shr_o,
  output logic                    rd_fst_o,
  // write ROM
  input  logic [EW-1:0]           wr_a_i,
  output logic [CW-1:0]           wr_col_o,
  output logic [IDX_W-1:0]        wr_rpos_o,
  output logic [NOW-1:0]          wr_noth_o,
  output logic [OTH*LW-1:0]       wr_ol_o,     // other layer k at [k*LW +: LW]
  output logic [OTH*LZ-1:0]       wr_osh_o,    // its relative shift at [k*LZ +: LZ]
  // unload shift
  input  logic [CW-1:0]           un_a_i,
  output logic [LZ-1:0]           un_sh_o
);
  localparam int LATENCY = 1;

  if (IDX_W < 1 || (1 << IDX_W) < DC_MAX)
    $error("dec_rom: IDX_W=%0d must hold a read slot 0..DC_MAX-1 (DC_MAX=%0d)", IDX_W, DC_MAX);
  if ((1 << LZ) < Z) $error("dec_rom: package LZ=%0d too small for Z=%0d", LZ, Z);

  // ---- tables as fixed-width constants (elaboration-time conversion of the package int arrays)
  typedef logic [CW-1:0]  col_t;
  typedef logic [LZ-1:0]  sh_t;
  function automatic logic [CW+2*LZ:0] rd_ent(input int e);
    return {col_t'(RD_COL[e]), sh_t'(RD_SHF[e]), sh_t'(RD_SHR[e]), RD_FST[e] != 0};
  endfunction
  function automatic logic [CW+IDX_W+NOW+OTH*(LW+LZ)-1:0] wr_ent(input int e);
    logic [OTH*LW-1:0] ol;
    logic [OTH*LZ-1:0] osh;
    for (int k = 0; k < OTH; k++) begin
      ol[k*LW +: LW]  = LW'(WR_OL[e][k]);
      osh[k*LZ +: LZ] = LZ'(WR_OSH[e][k]);
    end
    return {col_t'(WR_COL[e]), IDX_W'(WR_RPOS[e]), NOW'(WR_NOTH[e]), ol, osh};
  endfunction

  localparam int RDW = CW + 2 * LZ + 1;
  localparam int WRW = CW + IDX_W + NOW + OTH * (LW + LZ);
  logic [RDW-1:0] rd_tab [E];
  logic [WRW-1:0] wr_tab [E];
  logic [LZ-1:0]  un_tab [NB];
  for (genvar e = 0; e < E; e++) begin : g_tab
    assign rd_tab[e] = rd_ent(e);
    assign wr_tab[e] = wr_ent(e);
  end
  for (genvar c = 0; c < NB; c++) begin : g_un
    assign un_tab[c] = sh_t'(UNL_SH[c]);
  end

  // ---- registered outputs
  logic [RDW-1:0] rd_q;
  logic [WRW-1:0] wr_q;
  logic [LZ-1:0]  un_q;
  always_ff @(posedge clk) begin
    rd_q <= (32'(rd_a_i) < E)  ? rd_tab[rd_a_i] : '0;
    wr_q <= (32'(wr_a_i) < E)  ? wr_tab[wr_a_i] : '0;
    un_q <= (32'(un_a_i) < NB) ? un_tab[un_a_i] : '0;
  end
  assign {rd_col_o, rd_shf_o, rd_shr_o, rd_fst_o}          = rd_q;
  assign {wr_col_o, wr_rpos_o, wr_noth_o, wr_ol_o, wr_osh_o} = wr_q;
  assign un_sh_o = un_q;

endmodule
