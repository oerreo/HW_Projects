#!/usr/bin/env python3
"""nand-ecc-subsystem architecture diagram spec (hw-arch-drawio).

  python3 arch.py <out.drawio>        (from docs/diagrams: python3 gen/arch.py architecture.drawio)

Pages (system first, then the IP1 top and the modules below it, the shared bus modules, the IP3 top and the
modules below it, the small leaves on one page; pure wrappers such as cnu_array / vnu_array are drawn on the
page of their lane):
   1 system (build A) PS7 ports, PL interconnect (script basis, board unverified), DDR, IP3 ldpc_enc_top, IP1
                     ldpc_dec_top with IP2 llr_gen inside (N5-2 board build A: GP0, HP0/HP1, IRQ_F2P[1:0])
   2 ldpc_dec_top    u_axil, u_csr, call control, u_rd, u_lg (llr_gen), u_ld (llr_load), u_satf, u_core, u_op, u_wr
   3 ldpc_dec_csr    address decode, descriptor registers, LLR table, latch, check stage, call state, ERR,
                     counters, results, read mux
   4 ldpc_dec_core   u_ctrl (dec_ctrl), five ram_sdp, read shifter, R_old alignment, cnu_array, Q ring, vnu_array,
                     write inverse rotation (P < Z), et_unit, result record
   5 dec_ctrl        read pointer and rd_go (R1..R4), read pipeline, F record, plan / write pipeline (R5),
                     scoreboard, Q ring slots, credits, ET decision queue, codeword done
   6 cnu_lane        cnu_array of P cnu_lane: edge arithmetic, min1 / min2 accumulator, normalisation, F register
   7 vnu_lane        vnu_array of P vnu_lane: P2 register, R selection, APP update, output register
   8 et_unit         rotators and popcount, S register, hchg / chg, ET-B banks, snapshot, decision, nunsat
   9 llr_gen         IP2: unpack per format, LLR table, gearbox (lane pairs)
  10 llr_load        saturation, beat position and half credit, column assembly, write stage
  11 out_pack        record FIFO, record control, hard RAM read, unload rotation, pack register, output beat
  12 axil_slave      AXI4-Lite channel buffers -> register strobes (shared by both IPs)
  13 axi engines     axi_rd_eng and axi_wr_eng (shared by both IPs)
  14 ldpc_enc_top    u_axil, u_csr, call control, u_rd, u_core, u_wr
  15 ldpc_enc_csr    address decode, descriptor registers, latch, check stage, call state, ERR, counters
  16 ldpc_enc_core   column assembly, state IN / WAIT / PAR, enc_acc, parity beat select, output FIFO
  17 enc_acc         group phase, row shifters, row sums lam_q, parity network
  18 L0 leaves       cyc_shift, popcnt, sync_fifo, ram_sdp, dec_rom
  IP5 channel emulator and the FER loop (G4 passed, N4-12 .. N4-14):
  19 chan_emu_core   issue control, bit buffer, state buffer, xo_gen, ce_lane x G, sideband delay line, pack, output FIFO
  20 xo_gen          recurrence (J XOR tree), word pipeline (NST stages), scrambler, valid pipeline
  21 ce_lane         ce_state, six search stages, ce_tmem read ports, output register
  22 ce_tmem         write decode, six ram_sdp split by search stage
  23 fer_top         axil_slave + fer_csr + fer_loop (wiring only)
  24 fer_loop        dp_gen x 2, state FIFO, encoder, chan_emu_core, llr_gen, llr_load, decoder, out_pack, fer_cmp, loop control
  25 fer_csr         address decode, configuration registers, LUT, table write port, run control, ERR, shadows, read mux
  26 dp_gen          seed stage, stage A (state), stage B (message)
  27 sm_seed         digit-serial rng_seed
  28 fer_cmp         join, popcount, frame record, counters, stop rule
  29 system (build F) PS7 GP0 and IRQ_F2P[0] (script basis, board unverified), ic_ctrl 1 -> 1, fer_0 shell + fer_top

Every name, width, depth and latency is taken from the RTL files named in each page's source line (commit below).
Widths are written as the RTL expression and, after '=', the value of the default build (code m128: MB 8, NB 72,
Z 128, E 273, OTH 3; P = Z = 128, W_CH 6, W_M 7, W_A 8, IDX_W 6, QD 64, SH_PIPE 1, ET_LAT 3, LPB 16).
No synthesis was run: no LUT, BRAM or timing value is drawn. Cycle-level pipelines are in pipeline.drawio
(gen/pipe.py).
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', '..', '..', '..', '..', '.claude', 'skills', 'hw-arch-drawio', 'scripts'))
from drawio_arch import Page, write  # noqa: E402

COMMIT = 'e76caf3'
LEG_X = 1780


def src(files, extra=''):
    return 'Source: %s @ %s.%s' % (', '.join(files), COMMIT, (' ' + extra) if extra else '')


# ---------------------------------------------------------------------------
# 1 system
# ---------------------------------------------------------------------------
SYS_UNVER = ('PS7, interconnect, interrupt and address wiring: from fpga/sys/create_project.tcl (BUILD=A) and '
             'fpga/sys/src/*_bd.v. Vivado was not run: script basis, board unverified (system.md 12).')


def system():
    DX = 330
    p = Page('1 system (build A)', 'nand-ecc-subsystem build A: IP1 decoder (with IP2 llr_gen) + IP3 encoder on the Zybo Z7-20 PS7 '
             '(script basis, board unverified)',
             src(['rtl/l3/ldpc_dec_top.sv', 'rtl/l3/ldpc_enc_top.sv', 'fpga/sys/src/ldpc_dec_bd.v', 'fpga/sys/src/ldpc_enc_bd.v',
                  'fpga/sys/create_project.tcl', 'docs/spec/system.md 1', 'hierarchy.md 1, 6', 'ip1_arch.md 8', 'ip3_arch.md 6'],
                 'IP ports from the RTL; PS7 side from the Tcl script, never built in Vivado (UNVERIFIED). '
                 'Default build m128 (N 9216, K 8192), P = Z = 128. Build F (fer_top) is page 29.'))
    arm = p.box(20, 100, 200, 100, 'ARM Cortex-A9 (PS7)<br>bare-metal C (fpga/sys/sw):<br>sys_a.c, drv.c, hal_xil.c,<br>'
                'golden model, channel model', 'ext')
    ddr = p.box(20, 440, 200, 340, 'DDR (PS DDR controller)<br><br>info bits: K/8 B / cw<br>codeword image: OS / cw<br>'
                'LLR / index: N_B / cw<br>hard image: OS / cw<br>status: 8 B / cw<br><br>DMA area 2 MiB<br>(.bss, 64 B aligned)', 'mem')
    p.group(250, 80, 180, 700, 'PS7 ports (script)')
    gp0 = p.box(270, 150, 140, 60, 'M_AXI_GP0<br>AXI4-Lite master', 'ext')
    irqp = p.box(270, 305, 140, 60, 'IRQ_F2P[1:0]<br>GIC ID 61, 62', 'ext')
    hp1 = p.box(270, 450, 140, 70, 'S_AXI_HP1 (enc_0)<br>AXI3, 64 bit<br>to DDR', 'ext')
    hp0 = p.box(270, 600, 140, 70, 'S_AXI_HP0 (dec_0)<br>AXI3, 64 bit<br>to DDR', 'ext')
    p.box(270, 700, 140, 60, 'FCLK_CLK0 100 MHz<br>FCLK_RESET0_N<br>(-&gt; rst_ps7)', 'ext', fs=10)

    p.group(470, 80, 220, 700, 'PL interconnect (script)')
    icc = p.box(490, 130, 180, 100, '<b>ic_ctrl</b> 1 -&gt; 2<br>slot 0: dec_0 0x43C0_0000<br>slot 1: enc_0 0x43C1_0000<br>'
                '64 KiB each', 'bus', fs=10)
    icq = p.box(490, 305, 180, 60, '<b>irq_cat</b> (xlconcat)<br>In0 dec_0.irq, In1 enc_0.irq', 'bus', fs=10)
    ich1 = p.box(490, 450, 180, 70, '<b>ic_hp1</b> 1 -&gt; 1<br>AXI4 -&gt; AXI3', 'bus', fs=10)
    ich0 = p.box(490, 600, 180, 70, '<b>ic_hp0</b> 1 -&gt; 1<br>AXI4 -&gt; AXI3', 'bus', fs=10)
    p.box(490, 700, 180, 60, 'rst_ps7 (proc_sys_reset)<br>peripheral_aresetn -&gt; rst_n', 'bus', fs=10)

    g3 = p.group(470 + DX, 80, 1250, 260, 'IP3 ldpc_enc_top = enc_0 (shell ldpc_enc_bd, S_ADDR_W 16, IDW 6; page 14)', align='left')
    c3 = p.box(500 + DX, 200, 170, 90, 'u_axil <b>axil_slave</b><br>u_csr <b>ldpc_enc_csr</b><br>+ call control', 'bus')
    r3 = p.box(760 + DX, 210, 150, 70, 'u_rd<br><b>axi_rd_eng</b>', 'bus')
    k3 = p.box(1000 + DX, 190, 230, 110, 'u_core <b>ldpc_enc_core</b><br>enc_acc, RG 2, OFD 2<br>'
               'cycle KB G + RG + NPB<br>= 146 / cw [calc]', 'dp')
    w3 = p.box(1320 + DX, 210, 150, 70, 'u_wr<br><b>axi_wr_eng</b>', 'bus')
    p.note(1500 + DX, 110, 200, 110, 'info K = 8192 bit<br>-&gt; codeword [u | p0 .. p7]<br>N = 9216 bit<br>'
           'one write command per cw<br>(OB 1152 B)')
    p.edge(c3, r3, 'rcmd_q', 'ctrl')
    p.edge(r3, k3, 'rd_data<br>[64]', 'data', tf=(245 - 190) / 110.0)
    p.edge(k3, w3, 'cw_data<br>[64]', 'data', sf=(245 - 190) / 110.0)

    g1 = p.group(470 + DX, 390, 1250, 380, 'IP1 ldpc_dec_top = dec_0 (shell ldpc_dec_bd, P 128, S_ADDR_W 16, IDW 6; page 2)', align='left')
    c1 = p.box(500 + DX, 430, 170, 100, 'u_axil <b>axil_slave</b><br>u_csr <b>ldpc_dec_csr</b><br>LUT 64 x W_CH<br>'
               '+ call control', 'bus')
    r1 = p.box(500 + DX, 620, 150, 70, 'u_rd<br><b>axi_rd_eng</b>', 'bus')
    p.group(700 + DX, 580, 190, 150, 'IP2', align='left')
    l1 = p.box(720 + DX, 610, 150, 90, 'u_lg <b>llr_gen</b><br>fmt 0 / 1 / 2<br>(page 9)', 'dp')
    d1 = p.box(940 + DX, 620, 140, 70, 'u_ld<br><b>llr_load</b>', 'dp')
    k1 = p.box(1140 + DX, 590, 220, 130, 'u_core <b>ldpc_dec_core</b><br>layered min-sum, ET<br>'
               '276 N + 40 cycles / cw<br>(ET stop at N) [calc]', 'dp')
    o1 = p.box(1420 + DX, 620, 130, 70, 'u_op<br><b>out_pack</b>', 'dp')
    w1 = p.box(1590 + DX, 620, 110, 70, 'u_wr<br><b>axi_wr_eng</b>', 'bus')
    p.edge(c1, r1, 'rcmd_q', 'ctrl', s='b', t='t', sf=0.44, tf=(575 - 500) / 150.0)
    p.edge(c1, l1, 'op_fmt, lut [384]', 'ctrl', s='r', t='t', sf=0.5, pts=[(795 + DX, 480)])
    p.edge(r1, l1, 'rd_data<br>[64]', 'data', tf=(655 - 610) / 90.0)
    p.edge(l1, d1, 'lg_data<br>[128]', 'data', sf=(655 - 610) / 90.0)
    p.edge(d1, k1, 'llr_wdata<br>[768]', 'data', tf=(655 - 590) / 130.0)
    p.edge(k1, o1, 'hd_rdata<br>[128]', 'data', sf=(655 - 590) / 130.0)
    p.edge(o1, w1, 'wd_data<br>[64]', 'data')

    # PS7 side and interconnect
    p.edge(arm, ddr, 'load / store', 'data', s='b', t='t', both=True)
    p.edge(arm, gp0, 'register<br>access', 'ctrl', s='r', t='l', sf=0.25, tf=0.25, pts=[(245, 125), (245, 165)], lpos=0.0)
    p.edge(irqp, arm, 'irq', 'status', s='l', t='r', tf=0.9, pts=[(235, 335), (235, 190)], lpos=0.0)
    p.edge(gp0, icc, 'GP0', 'ctrl', s='r', t='l', sf=0.5, tf=(180 - 130) / 100.0, both=True)
    p.edge(icc, g3, 's_axi_*<br>addr [12], data [32]', 'ctrl', s='r', t='l', sf=0.5, tf=(180 - 80) / 260.0, both=True, lpos=0.0)
    p.edge(icc, g1, 's_axi_*', 'ctrl', s='r', t='l', sf=0.85, tf=(440 - 390) / 380.0, pts=[(735, 215), (735, 440)], both=True,
           lpos=0.9)
    p.edge(g3, icq, '', 'status', s='l', t='r', sf=(327 - 80) / 260.0, tf=(327 - 305) / 60.0, lpos=0.0)
    p.edge(g1, icq, '', 'status', s='l', t='r', sf=(410 - 390) / 380.0, tf=0.75, pts=[(770, 410), (770, 350)], lpos=-0.2)
    p.edge(icq, irqp, 'dout [1:0]', 'status', s='l', t='r', sf=0.5, tf=0.5, lpos=0.0)
    p.edge(ddr, hp1, '', 'data', s='r', t='l', sf=(485 - 440) / 340.0, tf=0.5, both=True)
    p.edge(ddr, hp0, '', 'data', s='r', t='l', sf=(635 - 440) / 340.0, tf=0.5, both=True)
    p.edge(hp1, ich1, 'AXI3', 'data', s='r', t='l', both=True)
    p.edge(hp0, ich0, 'AXI3', 'data', s='r', t='l', both=True)
    p.edge(ich1, g3, 'm_axi_* [64]<br>AXI4, IDW 6', 'data', s='r', t='b', tf=(826 - 800) / 1250.0, pts=[(705, 485), (705, 368), (826, 368)],
           both=True, lpos=-0.75)
    p.edge(ich0, g1, 'm_axi_* [64]<br>AXI4, IDW 6', 'data', s='r', t='l', tf=(635 - 390) / 380.0, both=True, lpos=0.0)

    p.note(20, 800, 410, 130,
           'Flow of the DDR batch calls (ip3_arch.md 6.3): ARM writes the information bits, IP3 writes the codeword '
           'images; the ARM (channel model, C) turns them into an LLR int8 / region index image; IP1 reads it '
           '(FLAGS.fmt 0 / 1 / 2) and writes the hard images and status records; the ARM compares with the golden. '
           'cache rule: flush before a call, invalidate after (system.md 6).')
    p.note(450, 800, 1580, 130,
           'UNVERIFIED (not built in Vivado, board not run): ' + SYS_UNVER + ' Burst limits: LEN &lt;= 15, INCR, ID 0, no 4 KiB crossing, so '
           'the 1 -&gt; 1 interconnects only convert AXI4 to AXI3. Two HP ports, one per master (no arbitration). '
           'One clock (FCLK_CLK0 100 MHz [requested]), peripheral_aresetn -&gt; rst_n of both IPs. irq_o = done_sticky (level), '
           'the program waits on the level (no handler). The FER loop is a separate build F (page 29), not in this bitstream.')
    p.legend(2080, 90)
    return p


# ---------------------------------------------------------------------------
# 2 ldpc_dec_top
# ---------------------------------------------------------------------------
def dec_top():
    p = Page('2 ldpc_dec_top', 'ldpc_dec_top: IP1 decoder top (instances, wiring, call control)',
             src(['rtl/l3/ldpc_dec_top.sv', 'docs/spec/hierarchy.md 3.5', 'ip1_arch.md 8.6, 8.7'],
                 'FCLK_MHZ 100, P = Z, SH_PIPE 1, QD 64, ET_LAT 3, ADDR_W 12, IDW 6, MAX_BURST 16, OUTS 4, RD_FIFO 64, '
                 'WR_FIFO 32, SATF_D 4, LPB = 16 (Z % 16 = 0). Engines: cfg_burst_i = cfg_outs_i = 0, err_clr_i = start.'))
    p.group(140, 80, 1590, 720, 'ldpc_dec_top', align='left')
    ax = p.box(180, 120, 150, 90, 'u_axil<br><b>axil_slave</b><br>ADDR_W 12, DATA_W 32', 'bus')
    cc = p.box(420, 120, 250, 110, 'call control<br>rcmd_q: read command valid<br>ndone_q, nrdy_q [16]<br>'
               'call_end, rd/wr_stall_ev, rd/wr_resp_ev', 'ctrl')
    cs = p.box(180, 270, 170, 290, 'u_csr<br><b>ldpc_dec_csr</b><br>C_CHK 2<br><br>registers, LUT,<br>descriptor check,<br>'
               'call state, ERR,<br>counters, results<br><br>(page 3)', 'bus')
    rd = p.box(420, 420, 140, 90, 'u_rd<br><b>axi_rd_eng</b><br>RD_FIFO 64', 'bus')
    lg = p.box(620, 420, 140, 90, 'u_lg<br><b>llr_gen</b><br>LPB 16 (page 9)', 'dp')
    ld = p.box(830, 420, 140, 90, 'u_ld<br><b>llr_load</b><br>LPB 16 (page 10)', 'dp')
    sf = p.box(830, 610, 140, 80, 'u_satf<br><b>sync_fifo</b><br>W 1, DEPTH SATF_D 4', 'mem')
    co = p.box(1110, 400, 190, 170, 'u_core<br><b>ldpc_dec_core</b><br>P 128, QD 64,<br>SH_PIPE 1, ET_LAT 3<br>'
               '(page 4)', 'dp')
    op = p.box(1430, 420, 150, 130, 'u_op<br><b>out_pack</b><br>(page 11)', 'dp')
    wr = p.box(1430, 660, 150, 90, 'u_wr<br><b>axi_wr_eng</b><br>WR_FIFO 32', 'bus')

    p.port(ax, 's_axi_* (AXI4-Lite)<br>addr [12], data [32]', 'l', 0.5, 'data', length=160)
    p.port(rd, 'm_axi_r* data [64]<br>(m_axi_ar* out)', 'b', 0.5, 'data', length=300)
    p.port(wr, 'm_axi_w* data [64]<br>(m_axi_aw*, b*)', 'r', 0.5, 'data', out=True, length=150)
    p.port(cs, 'irq_o (done_sticky)', 'b', 0.25, 'status', out=True, length=250)

    p.edge(ax, cs, 'reg_we, reg_wa [12], reg_wd [32]<br>reg_re, reg_ra [12] / reg_rd [32]', 'ctrl', s='b', t='t',
           both=True)
    p.edge(cs, cc, 'start (v), busy,<br>op_ncw [16]', 'ctrl', s='r', t='l', sf=(300 - 270) / 290.0,
           tf=(200 - 120) / 110.0, pts=[(385, 300), (385, 200)], lpos=0.4)
    p.edge(cc, cs, 'call_end, rd/wr_stall_ev,<br>rd/wr_resp_ev', 'status', s='b', t='r', sf=0.14,
           tf=(400 - 270) / 290.0, pts=[(455, 400)], lpos=-0.2)
    p.edge(cc, rd, 'rcmd_q<br>(cmd_valid_i)', 'ctrl', s='b', t='t', sf=(530 - 420) / 250.0, tf=(530 - 420) / 140.0)
    p.edge(cs, rd, 'op_in,<br>op_in_bytes [32]', 'ctrl', s='r', t='l', sf=(465 - 270) / 290.0, lpos=0.0, ldy=-22)
    p.edge(cs, lg, 'op_fmt [2], lut [64*W_CH = 384]', 'ctrl', s='r', t='b', sf=(540 - 270) / 290.0, pts=[(690, 540)],
           lpos=-0.35)
    p.edge(rd, lg, 'rd_data<br>[64]', 'data')
    p.edge(lg, ld, 'lg_data<br>[LPB*8 = 128]', 'data')
    p.edge(ld, co, 'llr_we, llr_waddr [8],<br>llr_wdata [P*W_CH = 768]', 'data', sf=0.3, tf=(447 - 400) / 170.0)
    p.edge(ld, co, 'll_rdy (llr_rdy_i)', 'ctrl', sf=0.8, tf=(492 - 400) / 170.0)
    p.edge(co, ld, 'llr_rel (rel_i)', 'status', s='t', t='t', sf=0.1, pts=[(1129, 380), (900, 380)], lpos=0.3)
    p.edge(ld, sf, 'rdy_o push,<br>sat_cw_o [1]', 'ctrl', s='b', t='t')
    p.edge(sf, op, 'st_sat (pop: cw_done)', 'status', s='r', t='b', sf=0.5, tf=0.2, pts=[(1460, 650)], lpos=-0.5)
    p.edge(sf, cs, 'st_sat', 'status', s='l', t='b', sf=0.5, tf=0.75, pts=[(307, 650)], lpos=-0.6)
    p.edge(co, op, 'cw_done, st_half, st_iters [6], st_ok,<br>st_nunsat [11], st_hchg [24]', 'status', s='t', t='t',
           sf=0.9, pts=[(1281, 350), (1505, 350)], lpos=0.3)
    p.edge(co, cs, 'cw_done, st_* (results)', 'status', s='t', t='r', sf=0.5, tf=(285 - 270) / 290.0,
           pts=[(1205, 285)], lpos=-0.8)
    p.edge(co, cc, 'in_wait_o, hd_wait_o (stall events)', 'status', s='t', t='r', sf=0.3, tf=(175 - 120) / 110.0,
           pts=[(1167, 175)], lpos=0.3)
    p.edge(op, co, 'hd_re, hd_raddr [8],<br>un_a [7], hd_free', 'ctrl', s='l', t='r', sf=0.25,
           tf=(452 - 400) / 170.0, lpos=0.0)
    p.edge(co, op, 'hd_rdata [P = 128],<br>un_sh [7]', 'data', s='r', t='l', sf=(527 - 400) / 170.0, tf=0.82)
    p.edge(cs, op, 'start, op_out, op_stat [32],<br>op_out_en, op_stat_en, op_out_info', 'ctrl', s='b',
           t='r', sf=0.6, tf=0.8, pts=[(282, 775), (1700, 775), (1700, 524)], lpos=-0.3)
    p.edge(op, wr, 'cmd_*<br>(addr, bytes [32])', 'ctrl', s='l', t='l', sf=0.9, tf=0.3, pts=[(1400, 537), (1400, 687)])
    p.edge(op, wr, 'wd_data<br>[64]', 'data', s='b', t='t', sf=0.6, tf=0.6)
    p.edge(wr, op, 'wr_done', 'status', s='r', t='r', sf=0.2, tf=0.3, pts=[(1620, 678), (1620, 459)])
    p.note(140, 820, 1590, 70,
           'Call: CTRL write s, check s+1 .. v (C_CHK 2), start in v: out_pack loads its address pointers, the read command '
           '(IN_ADDR, N_B(fmt) x NCW B) is presented from v+1. End e = cycle of the NCW-th out_pack done_o (last B of the '
           'codeword; with out_en = stat_en = 0 the half release). CYCLES = e - s. RD_STALL event = core in_wait_o while '
           'nrdy_q &lt; op_ncw; WR_STALL = core hd_wait_o; RD_RESP / WR_RESP = R beat / B with RRESP[1] / BRESP[1]; '
           'LLR_RANGE = llr_load range_ev_o. irq_o = done_sticky.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 3 ldpc_dec_csr
# ---------------------------------------------------------------------------
def dec_csr():
    p = Page('3 ldpc_dec_csr', 'ldpc_dec_csr: IP1 register file and call control (internal)',
             src(['rtl/l3/ldpc_dec_csr.sv', 'docs/spec/ip1_arch.md 8.1, 8.2, 8.6, 8.7', 'ip2_arch.md 3'],
                 'ADDR_W 12, FCLK_MHZ 100, C_CHK 2, W_CH 6. Registers 0x00..0x7C, LUT window 0x100..0x1FC. '
                 'Control registers reset; latched descriptor and check stage are datapath (enable only).'))
    p.group(140, 80, 1470, 640, 'ldpc_dec_csr', align='left')
    dec = p.box(180, 130, 190, 110, 'address decode<br>wr_hit / rd_hit: addr[31:8] = 0<br>lut_wr / lut_rd: = 1<br>'
                'wr_w / rd_w = addr[7:2]', 'bus')
    rg = p.box(450, 130, 230, 120, 'descriptor registers<br>in_r, out_r, stat_r, ncw_r [32]<br>itmax_r (reset 20),<br>'
               'flags_r [7] (0x0D), hth_r (4096)', 'bus')
    lut = p.box(450, 320, 230, 100, 'lut_q [64] x W_CH (6)<br>write: golden saturation of<br>wr_data[7:0], only while idle',
                'mem')
    la = p.box(780, 130, 250, 110, 'latched descriptor (acc, s)<br>op_in_addr_o, op_out_addr_o,<br>op_stat_addr_o, ncw_l,<br>itmax_l, flags_l, hth_l',
               'dp')
    ck = p.box(780, 320, 250, 140, 'check stage (s+1)<br>in_prod = cmul(ncw_l, N_B(fmt))<br>in_end_q, out_end_q,<br>'
               'stat_end_q [33], rng_ok_q<br>verdict v: desc_ok, al_ok', 'dp')
    st = p.box(1130, 130, 240, 130, 'call state<br>acc (s) = start_req &amp;&amp; idle<br>&amp;&amp; op 1<br>'
               'chk_q, ccnt_q: s+1 .. v<br>busy_q: v+1 .. e, done_q', 'ctrl')
    er = p.box(1130, 320, 240, 120, 'err_q [8] (W1C, set wins)<br>START_BUSY, BAD_OP, BAD_DESC,<br>MISALIGN, RD_RESP, '
               'WR_RESP,<br>LLR_RANGE, LUT_BUSY', 'ctrl')
    cn = p.box(780, 520, 250, 100, 'counters (s+1 .. e)<br>cyc_q [64], rdst_q, wrst_q<br>ops_q (at e)', 'ctrl')
    rs = p.box(1130, 500, 240, 130, 'results (each cw_done_i)<br>lst0_q, lst1_q, sumit_q,<br>nfail_q, maxit_q [6], ndone_q,'
               '<br>nsusp_q (hchg &gt;= hth_l),<br>sumh_q (saturating)', 'ctrl')
    rm = p.box(180, 500, 190, 110, 'read mux<br>ID 0x4C44_0002, CONFIG,<br>CODE_ID, CODE_HASH<br>(constants), all registers',
               'bus')

    p.port(dec, 'wr_en_i, wr_addr_i [12],<br>wr_data_i [32]', 'l', 0.3, 'ctrl', length=150)
    p.port(rm, 'rd_en_i, rd_addr_i [12]', 'l', 0.3, 'ctrl', length=150)
    p.port(rm, 'rd_data_o [32]', 'l', 0.75, 'data', out=True, length=150)
    p.port(st, 'start_o (v), busy_o,<br>done_sticky_o', 'r', 0.3, 'ctrl', out=True, length=260)
    p.port(st, 'call_end_i', 'r', 0.75, 'status', length=260)
    p.port(la, 'op_*_o (latched descriptor, list below)', 't', 0.5, 'ctrl', out=True, to=(1640, 96), pts=[(905, 96)])
    p.port(ck, 'op_in_bytes_o [32]', 'b', 0.5, 'ctrl', out=True, to=(1640, 480), pts=[(905, 480)])
    p.port(er, 'rd_resp_ev_i, wr_resp_ev_i,<br>llr_range_ev_i', 'r', 0.5, 'status', length=260)
    p.port(rs, 'cw_done_i, st_iters_i [6], st_ok_i,<br>st_nunsat_i [11], st_hchg_i [24], st_sat_i', 'r', 0.5, 'status',
           length=260)
    p.port(cn, 'rd_stall_ev_i, wr_stall_ev_i', 'b', 0.5, 'status', length=140)
    p.port(lut, 'lut_o [64*W_CH = 384]', 'b', 0.5, 'ctrl', out=True, to=(10, 680), pts=[(565, 680)])

    p.edge(dec, rg, 'wr_hit, wr_w [6],<br>wr_data [32]', 'ctrl', sf=0.3, tf=(163 - 130) / 120.0)
    p.edge(dec, lut, 'lut_wr, wr_w,<br>wr_data[7:0]', 'ctrl', s='r', t='l', sf=0.85, pts=[(410, 223), (410, 370)],
           lpos=0.6)
    p.edge(dec, st, 'ctrl_wr, start_req, op', 'ctrl', s='t', t='t', pts=[(275, 112), (1180, 112)],
           tf=50 / 240.0, lpos=0.4)
    p.edge(rg, la, 'at acc', 'data', sf=0.5, tf=(190 - 130) / 110.0)
    p.edge(la, ck, 'ncw_l, flags_l,<br>op_*_addr', 'data', s='b', t='t')
    p.edge(ck, st, 'desc_ok,<br>al_ok (v)', 'status', s='r', t='l', sf=(340 - 320) / 140.0, tf=(225 - 130) / 130.0,
           pts=[(1095, 340), (1095, 225)], lpos=0.0)
    p.edge(st, er, 'START_BUSY, BAD_OP,<br>BAD_DESC, MISALIGN', 'ctrl', s='b', t='t', sf=0.6, tf=0.6)
    p.edge(st, cn, 'busy: count,<br>acc: clear', 'ctrl', s='l', t='r', sf=0.95, pts=[(1060, 254), (1060, 570)],
           lpos=0.75)
    p.edge(cn, rm, 'all registers, lut_q (sign-extended)', 'data', s='l', t='r', sf=0.5, tf=0.5, pts=[(720, 570),
                                                                                                     (720, 555)])
    p.note(140, 740, 1470, 110,
           'op_*_o = op_in_addr_o, op_out_addr_o, op_stat_addr_o [32], op_ncw_o [16], op_iter_max_o [6], op_et_o [2], '
           'op_out_en_o, op_stat_en_o, op_out_info_o, op_fmt_o [2].<br>'
           '<b>Call (ip1_arch.md 8.2, 8.6)</b>: acc in s latches the descriptor and clears done_sticky, CYCLES, RD_STALL, '
           'WR_STALL and the results; s+1 computes N_B(fmt) x NCW, OS x NCW, 8 x NCW by shift-add (cmul, no multiplier) and '
           'the 33-bit end addresses; v = s + C_CHK gives start_o or BAD_DESC / MISALIGN (both may set). N_B = 9216 / 4608 / '
           '7376 B (fmt 0 / 1 / 2, m128). Idle = no check and no call, or the call_end_i cycle. LUT write while busy: '
           'ignored, LUT_BUSY. CTRL op other than 1: BAD_OP only.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 4 ldpc_dec_core
# ---------------------------------------------------------------------------
def dec_core():
    p = Page('4 ldpc_dec_core', 'ldpc_dec_core: IP1 decoder core (internal)',
             src(['rtl/l2/ldpc_dec_core.sv', 'docs/spec/hierarchy.md 3.4', 'ip1_arch.md 6.8'],
                 'P = Z = 128 (D 1), QD 64, SH_PIPE 1 (A 3, B 2, L 6), ET_LAT 3, W_CH 6, W_M 7, W_A 8, IDX_W 6, m128. '
                 'All RAMs ram_sdp RD_LAT 1, read-first. No backpressure inside: two half credits outside.'))
    p.group(140, 100, 1590, 800, 'ldpc_dec_core', align='left')
    ct = p.box(200, 170, 1300, 80, 'u_ctrl <b>dec_ctrl</b> (+ u_rom dec_rom): every RAM address and stage control at '
               'fixed offsets from a read t or a write w; scoreboard R1, Q ring slots R3, F / P2 R4, ET write gate R5, '
               'credits (page 5)', 'ctrl')
    ll = p.box(200, 330, 170, 90, 'u_llr <b>ram_sdp</b><br>2 NB D x P W_CH<br>= 144 x 768', 'mem')
    ap = p.box(200, 470, 170, 90, 'u_app <b>ram_sdp</b><br>NB D x P W_A<br>= 72 x 1024', 'mem')
    rr = p.box(200, 620, 170, 90, 'u_r <b>ram_sdp</b><br>E D x P W_M<br>= 273 x 896', 'mem')
    ex = p.box(450, 340, 120, 70, 'g_llr_ext<br>sign extend<br>W_CH -&gt; W_A', 'dp')
    sh = p.box(630, 440, 150, 110, 'u_rsh <b>cyc_shift</b><br>N P, W W_A, SRC2,<br>PIPE SH_PIPE (1)', 'dp')
    ro = p.box(630, 620, 150, 90, 'rold_q x SH_PIPE<br>(R_old aligned<br>with the shifter)', 'dp')
    cn = p.box(850, 430, 150, 200, 'u_cnu<br><b>cnu_array</b><br>P lanes<br>LAT_D 1,<br>LAT_RES 2<br>F register<br>(page 6)',
               'dp')
    qr = p.box(1070, 520, 140, 90, 'u_q <b>ram_sdp</b><br>(Q ring) QD x<br>P (W_A+2)<br>= 64 x 1280', 'mem')
    vn = p.box(1300, 430, 150, 200, 'u_vnu<br><b>vnu_array</b><br>P lanes<br>P2 register<br>LATENCY 1<br>(page 7)', 'dp')
    wr = p.box(1530, 330, 160, 110, 'g_wrot: u_wsh<br><b>cyc_shift</b> N P,<br>W W_A+1, PIPE 0<br>(P &lt; Z only;<br>'
               'P = Z: wires)', 'dp')
    hd = p.box(1530, 500, 160, 90, 'u_hd <b>ram_sdp</b><br>2 NB D x P<br>= 144 x 128', 'mem')
    et = p.box(1060, 700, 160, 90, 'u_et <b>et_unit</b><br>OTH 3, ET_LAT 3<br>(page 8)', 'dp')
    rs = p.box(1530, 700, 160, 110, 'result record<br>dok_q, dhchg_q<br>(each decision)<br>pend_q, done_q,<br>'
               's_*_q -&gt; st_*_o', 'ctrl')

    # ports
    p.port(ll, 'llr_we_i, llr_waddr_i [8],<br>llr_wdata_i [P*W_CH = 768]', 'l', 0.5, 'data', length=170)
    p.port(ct, 'run_i, iter_max_i [6], et_mode_i [2]', 't', 0.08, 'ctrl', length=70)
    p.port(ct, 'llr_rdy_i, hd_free_i', 't', 0.27, 'ctrl', length=70)
    p.port(ct, 'llr_rel_o, busy_o,<br>in_wait_o, hd_wait_o', 't', 0.46, 'status', out=True, length=70)
    p.port(ct, 'un_a_i [7]', 't', 0.62, 'ctrl', length=70)
    p.port(ct, 'un_sh_o [7]', 't', 0.74, 'ctrl', out=True, length=70)
    p.port(hd, 'hd_re_i, hd_raddr_i [8], hd_free_i', 'r', 0.25, 'ctrl', length=150)
    p.port(hd, 'hd_rdata_o [P = 128]', 'r', 0.75, 'data', out=True, length=150)
    p.port(rs, 'cw_done_o, st_iters_o [6], st_ok_o,<br>st_nunsat_o [11], st_hchg_o [24], st_half_o', 'r', 0.5,
           'status', out=True, length=110)

    # control from dec_ctrl (thin, top -> down)
    def cdown(dst, x, lab, lpos=-0.55):
        bx, by, bw, bh = p.geo[dst]
        p.edge(ct, dst, lab, 'ctrl', s='b', t='t', sf=(x - 200) / 1300.0, tf=(x - bx) / bw, lpos=lpos)
    cdown(ll, 250, 'llr_re,<br>raddr [8]')
    cdown(sh, 705, 'src, sh [7]<br>(t+1)')
    cdown(cn, 925, 'cnu_valid, first, last,<br>mask, slot [6] (t+A-1)')
    cdown(qr, 1140, 'q_we/re,<br>addr [6]', lpos=-0.7)
    cdown(vn, 1375, 'vnu_load, vnu_valid,<br>rpos [6] (w-B, w-1)')
    p.edge(ct, wr, 'wsh [7] (w)', 'ctrl', s='r', t='t', sf=0.5, tf=0.5, pts=[(1610, 210)], lpos=0.5)
    p.edge(ct, ap, 'app_re/we,<br>addr [7]', 'ctrl', s='b', t='r', sf=(400 - 200) / 1300.0, tf=0.15,
           pts=[(400, 483)], lpos=-0.8)
    p.edge(ct, rr, 'r_re/we, addr [9]', 'ctrl', s='b', t='r', sf=(415 - 200) / 1300.0, tf=0.15,
           pts=[(415, 633)], lpos=0.6)
    p.edge(ct, hd, 'hd_we,<br>waddr [8]', 'ctrl', s='b', t='l', sf=(1490 - 200) / 1300.0, tf=0.2,
           pts=[(1490, 518)], lpos=0.6)
    p.edge(ct, et, 'et_w_valid, et_layer, et_set, et_first,<br>et_noth, et_ol, et_osh, et_iter_end,<br>'
           'et_cw_clr, et_w_it, et_unit_it, et_par_first, et_mode', 'ctrl', s='b', t='t', sf=(1040 - 200) / 1300.0,
           tf=0.1, pts=[(1040, 680), (1076, 680)], lpos=0.62)
    # phase 1 data
    p.edge(ll, ex, 'llr_rdata<br>[768]', 'data', tf=0.5)
    p.edge(ex, sh, 'llr_ext [P*W_A]<br>(d2_i)', 'data', s='r', t='l', sf=0.5, tf=0.2, pts=[(600, 375), (600, 462)])
    p.edge(ap, sh, 'app_rdata<br>[P*W_A = 1024]', 'data', s='r', t='l', sf=0.5, tf=0.7, pts=[(540, 515), (540, 517)])
    p.edge(rr, ro, 'r_rdata<br>[P*W_M = 896]', 'data')
    p.edge(sh, cn, 'a_sh<br>[1024]', 'data', tf=(495 - 430) / 200.0)
    p.edge(ro, cn, 'rold<br>[896]', 'data', tf=(605 - 430) / 200.0, pts=[(815, 665), (815, 605)])
    p.edge(cn, vn, 'F: res_f1, res_f2 [P*(W_M-1) = 768],<br>res_idx [768], res_sgn [128]', 'data', sf=0.1, tf=0.1,
           lpos=0.0, ldy=-22)
    p.edge(cn, qr, 'q_new {ha, d}<br>[P*(W_A+2) = 1280]', 'data', sf=(565 - 430) / 200.0, tf=0.5, lpos=0.0, ldy=28)
    p.edge(qr, vn, 'q_rdata<br>[1280]', 'data', tf=(565 - 430) / 200.0, ldy=24)
    p.edge(cn, et, 'res_valid, par_any', 'status', s='b', t='l', sf=0.5, tf=0.75, pts=[(925, 767)], lpos=0.4)
    # phase 2 data
    p.edge(vn, wr, 'app_o [1024],<br>h [128]', 'data', s='r', t='l', sf=0.12, tf=0.5, pts=[(1470, 454), (1470, 385)],
           lpos=-0.2)
    p.edge(wr, hd, 'hd_wdata<br>[128]', 'data', s='b', t='t')
    p.edge(wr, ap, 'app_wdata [P*W_A = 1024]', 'data', s='r', t='l', sf=0.2, tf=0.5,
           pts=[(1710, 352), (1710, 870), (170, 870), (170, 515)], lpos=0.3)
    p.edge(vn, rr, 'rnew [P*W_M = 896]', 'data', s='b', t='b', sf=0.85, tf=0.5, pts=[(1427, 845), (285, 845)],
           lpos=0.6)
    p.edge(vn, et, 'h, ha = h ^ dlt<br>[128]', 'data', s='b', t='r', sf=0.3, tf=0.25, pts=[(1345, 722)], lpos=0.3)
    p.edge(et, ct, 'et_dec, et_stop', 'status', s='t', t='b', sf=0.95, tf=(1212 - 200) / 1300.0, lpos=0.55)
    p.edge(et, rs, 'synd_zero, stop, hchg [24],<br>ns_valid, nunsat [11]', 'status', s='r', t='l', sf=0.75,
           tf=(767 - 700) / 110.0, lpos=0.2)
    p.edge(ct, rs, 'c_done, c_iters [6], c_half', 'ctrl', s='b', t='t', sf=(1500 - 200) / 1300.0, tf=0.3,
           pts=[(1500, 670), (1578, 670)], lpos=0.85)
    p.note(140, 910, 1590, 60,
           'Read t: RAM address (llr or app, r) -&gt; t+1 data, src select + shifter -&gt; t+A-1 CNU input (R_old masked in '
           'iteration 1) -&gt; t+A Q ring write. Write w: Q ring read and P2 load at w-B, VNU at w-1, APP / R / hard RAM '
           'and et_unit write at w. cw_done_o = final decision + MB + 5 - ET_LAT (= 10). P = Z stores APP / hard in the '
           'lane order of the last writer (relative shift); P &lt; Z stores natural order in D strided words.')
    p.legend(LEG_X, 100)
    return p


# ---------------------------------------------------------------------------
# 5 dec_ctrl
# ---------------------------------------------------------------------------
def dec_ctrl():
    p = Page('5 dec_ctrl', 'dec_ctrl: schedule controller of the decoder core (internal)',
             src(['rtl/l1/dec_ctrl.sv', 'docs/spec/ip1_arch.md 6.2, 6.7'],
                 'A = SH_PIPE + 2 = 3, B = 2, L = A + 1 + B = 6, KW = A + B = 5, GW 5. Unit = (layer r, check set g), '
                 'g &lt; D = Z / P. Model: model/tools/ldsched.py Sim (cycle-identical without stalls).'))
    p.group(140, 80, 1580, 760, 'dec_ctrl', align='left')
    p.group(170, 120, 760, 430, 'read side (cycle t of a read)', align='left')
    pt = p.box(200, 160, 250, 130, 'read pointer<br>rd_new_q, rd_cw_q, rd_it_q,<br>rd_r_q, rd_g_q, rd_j_q, rd_e_q<br>'
               'rd_itmax_q, rd_et_q, rd_mode_q,<br>rd_tag_q (toggles per iteration)', 'ctrl')
    go = p.box(200, 360, 250, 150, 'rd_go = ok_new &amp;&amp; ok_sb<br>&amp;&amp; ok_q &amp;&amp; ok_f<br>'
               'ok_new: run_i, LLR half<br>ok_sb: R1 (src_llr or sb = 0)<br>ok_q: R3 slot free<br>ok_f: R4 F moved',
               'ctrl')
    rom = p.box(520, 160, 170, 110, 'u_rom <b>dec_rom</b><br>read / write ROM,<br>UNL_SH<br>(LATENCY 1)', 'mem')
    la = p.box(760, 160, 150, 90, 'llr_av_q [2]<br>LLR halves<br>(credit)', 'ctrl')
    rp = p.box(520, 360, 390, 160, 'read pipeline rp_*[1..A] (control reset, fields enable)<br>'
               't: llr_re / app_re + raddr, r_re + raddr<br>t+1: src_o, sh_o<br>'
               't+A-1: cnu_valid/first/last_o, mask_o, slot_o<br>t+A: q_we_o, q_waddr_o<br>'
               't+A+1: et_unit_it_o, et_par_first_o', 'ctrl')
    sb = p.box(200, 600, 220, 100, 'sb_q [NB*D] x 2 bit<br>R1 scoreboard<br>(+1 read, -1 write)', 'mem')
    ql = p.box(470, 600, 220, 100, 'qlive_q, qdef_q [QD]<br>R3 Q ring slots<br>(deferred frees)', 'mem')
    fr = p.box(740, 600, 220, 100, 'F record f_q (unit_t)<br>f_valid_q, fbusy_q (R4)', 'ctrl')

    p.group(990, 120, 700, 430, 'plan / write side (write w = plan + KW)', align='left')
    pl = p.box(1020, 160, 300, 140, 'plan control<br>p_act_q, p_wait_q, p_q, p_i_q<br>plan_start, replan, cancel<br>'
               'R5 gate: gate_pend_q, late_q, gcnt_q<br>(predictive plan, cancel if late)', 'ctrl')
    ha = p.box(1390, 160, 150, 90, 'hd_av_q [2]<br>hard halves<br>(credit)', 'ctrl')
    wp = p.box(1020, 360, 330, 160, 'write pipeline wv_q / wo_q [1..KW] (wop_t)<br>'
               'w-B: q_re_o, q_raddr_o, vnu_load_o<br>w-1: vnu_valid_o, rpos_o<br>'
               'w: app_we_o, r_we_o, hd_we_o + waddr, wsh_o<br>et_w_valid_o, et_layer_o, et_first_o, ...<br>'
               'et_iter_end_o, et_cw_clr_o', 'ctrl')
    dq = p.box(1420, 360, 250, 90, 'ET decision queue dq_q [2]<br>dec_cnt_q; abort (stop),<br>release_def', 'ctrl')
    dn = p.box(1420, 480, 250, 60, 'done_q, half_q, iters_q, ncw_q', 'ctrl')

    # ports
    p.port(pt, 'run_i, iter_max_i [6],<br>et_mode_i [2]', 'l', 0.5, 'ctrl', length=150)
    p.port(la, 'llr_rdy_i', 't', 0.3, 'ctrl', length=70)
    p.port(la, 'in_wait_o', 't', 0.75, 'status', out=True, length=70)
    p.port(rom, 'un_a_i [7] / un_sh_o [7]', 't', 0.5, 'ctrl', length=70)
    p.port(rp, 'llr_rel_o, llr_re_o, llr_raddr_o [8], app_re_o, app_raddr_o [7], r_re_o, r_raddr_o [9], src_o, sh_o [7],'
           '<br>cnu_valid_o, cnu_first_o, cnu_last_o, mask_o, slot_o [6], q_we_o, q_waddr_o [6], et_unit_it_o, '
           'et_par_first_o', 'b', 0.6, 'ctrl', out=True, to=(1750, 790), pts=[(754, 790)])
    p.port(wp, 'q_re_o, q_raddr_o [6], vnu_load_o, vnu_valid_o, rpos_o [6], app/r/hd_we_o, app_waddr_o [7],<br>'
           'r_waddr_o [9], hd_waddr_o [8], wsh_o [7], et_w_valid_o, et_layer_o [3], et_first_o, et_noth_o [2],<br>'
           'et_ol_o [9], et_osh_o [21], et_iter_end_o, et_cw_clr_o, et_set_o, et_w_it_o', 'b', 0.5, 'ctrl', out=True,
           to=(1750, 720), pts=[(1190, 720)])
    p.port(ha, 'hd_free_i', 't', 0.3, 'ctrl', length=70)
    p.port(ha, 'hd_wait_o', 't', 0.75, 'status', out=True, length=70)
    p.port(dq, 'et_dec_i, et_stop_i', 'r', 0.3, 'status', length=80)
    p.port(dq, 'et_mode_o [2]', 'r', 0.75, 'ctrl', out=True, length=80)
    p.port(dn, 'cw_done_o, cw_half_o,<br>cw_iters_o [6], busy_o', 'r', 0.5, 'status', out=True, length=80)

    p.edge(pt, go, 'pointer, src_llr,<br>last_slot', 'ctrl', s='b', t='t')
    p.edge(pt, rom, 'rd_a = nx_e', 'ctrl', sf=0.3, tf=0.3)
    p.edge(rom, go, 'RD_COL, RD_SHF,<br>RD_SHR, RD_FST', 'ctrl', s='b', t='r', sf=0.3, tf=0.2, pts=[(571, 390)],
           lpos=-0.3)
    p.edge(go, rp, 'rd_go', 'ctrl', s='r', t='l', sf=0.5, tf=(435 - 360) / 160.0)
    p.edge(go, pt, 'nx_* (advance)', 'ctrl', s='l', t='l', sf=0.8, tf=0.8, pts=[(185, 480), (185, 264)], lpos=0.5)
    p.edge(la, go, 'llr_av_q != 0', 'status', s='b', t='r', sf=0.5, tf=0.08, pts=[(835, 330), (480, 330), (480, 372)],
           lpos=-0.5)
    p.edge(sb, go, 'sb_q[rd_ai]', 'status', s='t', t='b', sf=0.3, tf=0.3)
    p.edge(ql, go, 'qlive_q[qptr]', 'status', s='t', t='b', sf=0.2, tf=0.8, pts=[(514, 560), (400, 560)], lpos=-0.5)
    p.edge(fr, go, 'fbusy_q', 'status', s='t', t='r', sf=0.15, tf=0.9, pts=[(773, 575), (470, 575), (470, 495)],
           lpos=-0.6)
    p.edge(rp, fr, 'unit end: F record', 'ctrl', s='b', t='t', sf=0.85, tf=0.75, lpos=0.0)
    p.edge(fr, pl, 'f_q, f_valid_q', 'ctrl', s='r', t='l', sf=0.5, tf=0.85, pts=[(975, 650), (975, 279)], lpos=0.6)
    p.edge(pl, wp, 'plan (op_new)', 'ctrl', s='b', t='t', sf=0.4, tf=0.35)
    p.edge(pl, rom, 'wr_a', 'ctrl', s='t', t='t', sf=0.2, tf=0.75, pts=[(1080, 100), (647, 100)], lpos=0.0)
    p.edge(ha, pl, 'hd_ok', 'status', s='l', t='r', sf=0.5, tf=0.3)
    p.edge(wp, dq, 'dpush', 'ctrl', s='r', t='l', sf=0.3, tf=0.4)
    p.edge(dq, pl, 'dec_ok, abort,<br>release_def', 'status', s='t', t='r', sf=0.3, tf=0.8, pts=[(1495, 272)],
           lpos=0.3)
    p.edge(dq, dn, 'dec_pop', 'ctrl', s='b', t='t')
    p.edge(wp, sb, 'wr (-1 at w_ai)', 'ctrl', s='b', t='b', sf=0.15, tf=0.5, pts=[(1071, 760), (310, 760)], lpos=0.5)
    p.note(140, 860, 1580, 80,
           'R1 scoreboard: 2-bit count per APP word, read waits while not 0 (LLR reads do not). R2 one read and one write '
           'per cycle. R3 Q ring slot freed at the plan of its write (A cycles before the Q read). R4 last read of a unit '
           'waits for the previous unit\'s P2 load. R5 first write of iteration i+1 (ET on) or of a new codeword waits '
           'for the ET decision: planned predictively, cancelled and re-planned if late; a \'stop\' (abort) drops the '
           'speculative reads and clears scoreboard, Q ring and F. R6 at the iteration limit the next codeword is read at once.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 6 cnu_lane (cnu_array)
# ---------------------------------------------------------------------------
def cnu():
    p = Page('6 cnu_lane', 'cnu_array / cnu_lane: check node update, phase 1 (internal of one lane)',
             src(['rtl/l1/cnu_array.sv', 'rtl/l0/cnu_lane.sv', 'docs/spec/numeric.md 4.4', 'ip1_arch.md 6.2'],
                 'P 128, W_A 8, W_M 7, IDX_W 6, NMS_NUM 12 (MMAX 63, FMAX 47). One edge (block column) per cycle; a unit = '
                 'the edges first_i .. last_i of one check. Lane i = check i (P = Z), check g + D i (P &lt; Z).'))
    p.group(140, 80, 1560, 690, 'cnu_array: P x cnu_lane, common control', align='left')
    p.group(180, 160, 1300, 440, 'g_lane[i].u_lane: cnu_lane', align='left')
    re = p.box(240, 220, 200, 80, 'rold_e = mask_i ? 0 : rold_i<br>[W_A+1 = 9]', 'dp')
    dd = p.box(510, 220, 200, 80, 'd = a_i - rold_e<br>[W_A+1 = 9] (exact)', 'dp')
    mg = p.box(780, 220, 210, 80, 'absd = |d|<br>mag = min(absd, MMAX)<br>[W_M-1 = 6]', 'dp')
    ct = p.box(240, 400, 200, 110, 'control (reset)<br>dv_q, last_q, res_q<br>LAT_D 1, LAT_RES 2', 'ctrl')
    dr = p.box(510, 400, 200, 80, 'd_o [9], ha_o = a_i &lt; 0<br>(enable valid_i)', 'dp')
    ac = p.box(780, 380, 240, 150, 'accumulator (enable valid_i)<br>first_i: m1 = m2 = MMAX, idx 0<br>mag &lt; m1: m2 = m1, m1 = mag,<br>'
               'idx = slot_i; else mag &lt; m2: m2<br>m1_q, m2_q [6], id_q [6]<br>sg_q ^= d &lt; 0, pr_q ^= a_i &lt; 0', 'dp')
    cr = p.box(1080, 220, 170, 80, 'corr(m) =<br>(m * NMS_NUM) &gt;&gt; 4', 'dp')
    fr = p.box(1300, 380, 160, 150, 'F register<br>(enable last_q)<br>f1_o, f2_o<br>[W_M-1 = 6]<br>idx_o [6],<br>sgn_o, par_o', 'dp')
    qp = p.box(510, 640, 200, 80, 'q_o lane i = {ha, d}<br>[W_A+2 = 10]', 'dp')
    pa = p.box(1300, 640, 160, 80, 'par_any_o =<br>| res_par_o', 'dp')

    p.port(re, 'rold_i [P*W_M = 896]<br>lane [W_M = 7], mask_i', 'l', 0.5, 'data', length=220)
    p.port(dd, 'a_i [P*W_A = 1024]<br>lane [W_A = 8]', 't', 0.5, 'data', length=140)
    p.port(ct, 'valid_i, first_i,<br>last_i', 'l', 0.5, 'ctrl', length=220)
    p.port(ac, 'slot_i [IDX_W = 6]', 'b', 0.5, 'ctrl', length=260)
    p.port(ct, 'dv_o, res_valid_o<br>(lane 0)', 'b', 0.5, 'ctrl', out=True, length=280)
    p.port(qp, 'q_o [P*(W_A+2) = 1280]', 'r', 0.5, 'data', out=True, length=150)
    p.port(fr, 'res_f1_o, res_f2_o [P*(W_M-1) = 768],<br>res_idx_o [P*IDX_W = 768],<br>res_sgn_o, res_par_o [P]', 'r', 0.5,
           'data', out=True, length=280)
    p.port(pa, 'par_any_o', 'r', 0.5, 'status', out=True, length=280)

    p.edge(re, dd, 'rold_e', 'data')
    p.edge(dd, mg, 'd', 'data')
    p.edge(dd, dr, 'd, a_i sign', 'data', s='b', t='t')
    p.edge(mg, ac, 'mag [6]', 'data', s='b', t='t', sf=0.5, tf=105 / 240.0)
    p.edge(dd, ac, 'd &lt; 0, a_i &lt; 0', 'data', s='r', t='l', sf=0.85, tf=0.85, pts=[(745, 288), (745, 507)],
           lpos=0.6)
    p.edge(ac, cr, 'm1_q, m2_q', 'data', s='r', t='b', sf=0.2, tf=0.5, pts=[(1165, 410)])
    p.edge(cr, fr, 'f(m1), f(m2)', 'data', s='r', t='t', pts=[(1380, 260)])
    p.edge(ac, fr, 'id_q, sg_q, pr_q', 'data', s='r', t='l', sf=0.8, tf=0.8)
    p.edge(ct, ac, 'valid_i (enable),<br>first_i', 'ctrl', s='r', t='l', sf=0.85, tf=0.95, pts=[(470, 493), (470, 522)],
           lpos=0.5)
    p.edge(ct, fr, 'last_q (load F)', 'ctrl', s='b', t='b', sf=0.25, tf=0.3, pts=[(290, 570), (1348, 570)], lpos=0.4)
    p.edge(dr, qp, 'd_o, ha_o', 'data', s='b', t='t')
    p.edge(fr, pa, 'res_par_o [P]', 'status', s='b', t='t')
    p.note(140, 790, 1560, 60,
           'Tie: strict &lt;, so on equal magnitudes the earlier edge stays min1 (ROM read order; golden with the same column '
           'order, g_cfg_order). A new unit may start in the cycle after last_i. The F register holds until the next res_valid_o; '
           'dec_ctrl moves it to P2 of vnu_array before the next unit result (R4).')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 7 vnu_lane (vnu_array)
# ---------------------------------------------------------------------------
def vnu():
    p = Page('7 vnu_lane', 'vnu_array / vnu_lane: variable node update, phase 2 (internal of one lane)',
             src(['rtl/l1/vnu_array.sv', 'rtl/l0/vnu_lane.sv', 'docs/spec/numeric.md 4.2, 4.4'],
                 'P 128, W_A 8, W_M 7, IDX_W 6, AUPD 1 (EXACT). MMAX 63, AMAX 127. LATENCY 1. A valid_i in the load_i cycle '
                 'uses the old P2 (register semantics).'))
    p.group(140, 80, 1560, 560, 'vnu_array: P x vnu_lane, common load_i, valid_i, rpos_i', align='left')
    p.group(180, 150, 1300, 450, 'g_lane[i].u_lane: vnu_lane', align='left')
    p2 = p.box(240, 210, 220, 120, 'P2 register (enable load_i)<br>p_f1, p_f2 [W_M-1 = 6],<br>p_idx [6], p_sgn', 'dp')
    rs = p.box(560, 200, 260, 140, 'R selection<br>sq = d_i &lt; 0<br>m = (rpos_i == p_idx) ? p_f2 : p_f1<br>'
               'rnew = (p_sgn ^ sq) ? -m : m<br>[W_M = 7]', 'dp')
    bs = p.box(560, 420, 260, 100, 'g_exact (AUPD 1): base = d_i<br>g_sat (AUPD 0): base =<br>sat(d_i, MMAX)', 'dp')
    sm = p.box(900, 300, 250, 120, 'sum = base + rnew [W_A+2]<br>app = sat(sum, AMAX)<br>[W_A = 8]<br>'
               'h = app &lt; 0, dlt = h ^ ha_i', 'dp')
    oq = p.box(1220, 280, 220, 160, 'output register<br>(enable valid_i)<br>rnew_o [7], app_o [8],<br>h_o, dlt_o<br>'
               'v_q (reset): valid_o', 'dp')
    p.port(p2, 'load_i, f1_i, f2_i [P*(W_M-1) = 768],<br>idx_i [768], sgn_i [P]', 'l', 0.5, 'data', length=220)
    p.port(bs, 'q_i [P*(W_A+2) = 1280]<br>lane: d_i [W_A+1], ha_i', 'l', 0.5, 'data', length=420)
    p.port(rs, 'rpos_i [IDX_W = 6]', 't', 0.5, 'ctrl', length=125)
    p.port(oq, 'valid_i', 't', 0.5, 'ctrl', length=205)
    p.port(oq, 'rnew_o [P*W_M = 896], app_o [P*W_A = 1024],<br>h_o [P], dlt_o [P], valid_o (lane 0)', 'r', 0.5,
           'data', out=True, length=300)
    p.edge(p2, rs, 'p_f1, p_f2, p_idx,<br>p_sgn', 'data', tf=(270 - 200) / 140.0)
    p.edge(bs, rs, 'd_i sign', 'data', s='t', t='b', sf=0.3, tf=0.3)
    p.edge(rs, sm, 'rnew [7]', 'data', s='r', t='l', sf=0.6, tf=0.2, pts=[(860, 284), (860, 324)])
    p.edge(bs, sm, 'base [W_A+1]', 'data', s='r', t='l', sf=0.4, tf=0.8, pts=[(860, 460), (860, 396)])
    p.edge(sm, oq, 'rnew, app, h, dlt', 'data')
    p.note(140, 660, 1560, 50,
           'AUPD 1 (EXACT, build default): APP = sat(d + R_new) with d = a - R_old unsaturated (numeric.md 4.2, scope.md '
           'decision 2). AUPD 0 (SAT) is kept for comparison runs. dlt = h ^ ha is the hard change of the edge (et_unit).')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 8 et_unit
# ---------------------------------------------------------------------------
def etu():
    p = Page('8 et_unit', 'et_unit: early termination (ET-A syndrome, ET-B flags, hchg, nunsat), internal',
             src(['rtl/l1/et_unit.sv', 'docs/spec/ip1_arch.md 6.4, 6.4.1'],
                 'Z 128, MB 8, P 128 (D 1), OTH 3, ET_LAT 3 (INT_LAT 3), NUNSAT_W 11, HCHG_W 24. t = cycle of the iter_end write: '
                 'decision dec_valid_o at t + ET_LAT, nunsat_valid_o at t + NUNSAT_LAT = t + MB + 4.'))
    p.group(140, 80, 1580, 720, 'et_unit', align='left')
    d0 = p.box(220, 160, 200, 90, 'dc = h_i ^ ha_i<br>ds = w_first_i ? h_i : dc<br>[P = 128]', 'dp')
    tg = p.box(220, 320, 200, 120, 'target of other k<br>x = (set0 - osh[k]) mod Z<br>row ol[k], set x mod D,<br>'
               'sh = -(x div D) mod P', 'dp')
    rt = p.box(490, 150, 220, 110, 'g_oth[k].u_rot <b>cyc_shift</b><br>x OTH (3): N P, W 1, PIPE 1<br>'
               'valid: w_valid_i &amp;&amp; noth_i &gt; k', 'dp')
    pc = p.box(490, 460, 220, 70, 'u_pc <b>popcnt</b><br>N P, PIPE 1 (dc)', 'dp')
    sa = p.box(780, 150, 220, 120, 'stage A registers<br>a_v, a_end (reset)<br>a_row, a_set, a_ds, a_it,<br>a_trow, a_tset',
               'dp')
    sq = p.box(1070, 140, 240, 140, 's_q [MB*Z = 1024]<br>S register (reset; cw_clr_i: 0)<br>s_q ^= s_mask: own row a_ds<br>'
               '+ OTH rotated rows rq[k]', 'mem')
    hc = p.box(1070, 330, 240, 110, 'hchg_acc [24] += pc_cnt<br>(saturating)<br>chg_acc, chg_fin<br>(hard change in iteration)',
               'ctrl')
    pb = p.box(780, 560, 260, 90, 'pb [2] ET-B banks (by tag)<br>pb[unit_it_i] = par_bad_i |<br>(pb &amp; ~par_first_i)', 'ctrl')
    sb = p.box(1390, 140, 240, 150, 'stage B snapshot (b_end)<br>c_por [MB] (row OR)<br>snap_q [1024], c_hchg [24],<br>'
               'c_chg, c_pbad = pb[b_it]<br>c_v (reset)', 'dp')
    dc = p.box(1390, 350, 240, 130, 'stage C decision<br>c_sz = ~|c_por<br>c_etb = ~c_pbad &amp; ~c_chg<br>'
               'g_dly: ET_LAT - 3 registers<br>(none at ET_LAT 3)', 'ctrl')
    ns = p.box(1070, 640, 240, 100, 'nunsat control: ns_busy, ns_row,<br>ns_sel (row per cycle)<br>ns_acc [11], ns_v (reset)',
               'ctrl')
    nu = p.box(1390, 650, 240, 80, 'u_ns <b>popcnt</b><br>N Z, PIPE 1', 'dp')

    p.port(d0, 'h_i, ha_i [P = 128], w_first_i', 'l', 0.5, 'data', length=200)
    p.port(tg, 'w_set_i, noth_i [2],<br>ol_i [OTH*LW = 9],<br>osh_i [OTH*LZ = 21]', 'l', 0.5, 'ctrl', length=200)
    p.port(sa, 'w_valid_i, w_layer_i [3],<br>iter_end_i, w_it_i', 't', 0.5, 'ctrl', length=70)
    p.port(sq, 'cw_clr_i', 't', 0.5, 'ctrl', length=60)
    p.port(pb, 'par_valid_i, par_bad_i,<br>par_first_i, unit_it_i', 'l', 0.5, 'status', length=660)
    p.port(dc, 'dec_valid_o, synd_zero_o, etb_ok_o,<br>hchg_o [24], stop_o (by mode_i [2])', 'r', 0.5, 'status',
           out=True, length=130)
    p.port(ns, 'nunsat_valid_o, nunsat_o [11]', 'b', 0.5, 'status', out=True, length=90)

    p.edge(d0, rt, 'ds', 'data', sf=0.3, tf=0.3)
    p.edge(tg, rt, 'sh [7]', 'ctrl', s='r', t='b', sf=0.2, tf=0.3, pts=[(556, 344)])
    p.edge(d0, pc, 'dc', 'data', s='r', t='l', sf=0.8, tf=0.5, pts=[(450, 232), (450, 495)])
    p.edge(rt, sa, 'rv[k], rq[k] [128]', 'data', tf=(205 - 150) / 120.0)
    p.edge(tg, sa, 'trow0, tset0', 'ctrl', s='r', t='b', sf=0.8, tf=0.5, pts=[(890, 416)])
    p.edge(sa, sq, 's_mask', 'data', tf=(210 - 140) / 140.0)
    p.edge(pc, hc, 'pc_cnt [8]', 'data', s='r', t='l', sf=0.5, tf=0.5, pts=[(1040, 495), (1040, 385)], lpos=-0.4)
    p.edge(sq, sb, 's_q', 'data', tf=(210 - 140) / 150.0)
    p.edge(hc, sb, 'hchg_acc, chg_fin', 'ctrl', s='r', t='l', sf=0.3, tf=0.85, pts=[(1365, 363), (1365, 267)], lpos=0.5)
    p.edge(pb, sb, 'pb[b_it]', 'status', s='r', t='b', sf=0.3, tf=0.2, pts=[(1345, 587), (1345, 320), (1438, 320)],
           lpos=0.2)
    p.edge(sb, dc, 'c_por, c_chg,<br>c_pbad', 'ctrl', s='b', t='t', sf=0.7, tf=0.7)
    p.edge(dc, ns, 'c_v (start)', 'ctrl', s='l', t='t', sf=0.9, tf=0.75, pts=[(1250, 467)], lpos=0.0)
    p.edge(sb, nu, 'snap_q row ns_sel [Z]', 'data', s='r', t='r', sf=0.8, tf=0.5, pts=[(1680, 260), (1680, 690)],
           lpos=0.6)
    p.edge(ns, nu, 'ns_sel, ns_feed', 'ctrl', s='r', t='l', sf=0.3, tf=0.3)
    p.edge(nu, ns, 'nc_cnt [8]', 'data', s='b', t='r', sf=0.3, tf=0.8, pts=[(1462, 770), (1340, 770), (1340, 720)])
    p.note(140, 820, 1580, 60,
           'P = Z: other layer k gets ds rotated by sh = osh (ROM WR_OSH). P &lt; Z: S is stored as MB D words of P bits and the '
           'target word is (ol[k], x mod D). Contract: two iterations in flight have different tags (w_it_i, unit_it_i), '
           'decisions at least MB + 2 cycles apart, cw_clr_i from the previous codeword\'s last dec_valid_o.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 9 llr_gen
# ---------------------------------------------------------------------------
def lgen():
    p = Page('9 llr_gen', 'llr_gen: IP2 input unpack, LLR table and gearbox (internal)',
             src(['rtl/l1/llr_gen.sv', 'docs/spec/ip2_arch.md 2, 4.2'],
                 'Z 128, NB 72 (N 9216), W_CH 6, LPB 16: BL = LPB + 14 = 30 lanes, NP 15 pairs. fmt fixed during a call (LG_FMT '
                 'check). Input lane accepted in t can leave in the output beat of t + 1.'))
    p.group(140, 80, 1400, 560, 'llr_gen', align='left')
    up = p.box(240, 170, 300, 160, 'g_lane[l], l = 0 .. 15 (unpack, LUT)<br>idx = fmt 2 (l &lt; 10): in_data_i[6l +: 6]<br>'
               'else {00, in_data_i[4l +: 4]}<br>e = lut_i[idx] [W_CH]<br>v[l] = fmt 0 (l &lt; 8): in_data_i[8l +: 8]<br>'
               'else sext(e) [8]', 'dp')
    kv = p.box(240, 420, 300, 110, 'k = 8 / 16 / 10 (fmt 0 / 1 / 2)<br>kv = min(k, rem_q)<br>rem_q (reset N): cells left<br>'
               'in the codeword', 'ctrl')
    gb = p.box(640, 170, 330, 160, 'gearbox buf_q [NP x 16] (lane pairs)<br>buf_s = buf_q shifted by LPB lanes<br>'
               'on out_hs<br>buf_d: insert pairs of v at pair n_a<br>(2p &lt; kv), enable in_hs || out_hs', 'dp')
    nn = p.box(640, 420, 330, 110, 'n_q (pairs, reset 0)<br>n_a = n_q - (out_hs ? LPB/2 : 0)<br>n_q &lt;= n_a + kv/2<br>'
               'in_ready_o = n_a &lt; LPB/2', 'ctrl')
    ob = p.box(1080, 200, 220, 100, 'out_data_o =<br>buf_q lanes 0 .. LPB-1<br>out_valid_o = n_q &gt;= LPB/2', 'dp')
    p.port(up, 'in_data_i [64]', 'l', 0.4, 'data', length=200)
    p.port(nn, 'in_valid_i / in_ready_o', 'b', 0.3, 'ctrl', out=False, to=(20, 590), pts=[(739, 590)])
    p.port(up, 'fmt_i [2], lut_i [64*W_CH = 384]', 't', 0.5, 'ctrl', length=85)
    p.port(ob, 'out_data_o [LPB*8 = 128]', 'r', 0.3, 'data', out=True, length=180)
    p.port(ob, 'out_valid_o / out_ready_i', 'r', 0.8, 'ctrl', out=True, length=180)
    p.edge(up, gb, 'v[0..15] [8]', 'data')
    p.edge(kv, gb, 'kv', 'ctrl', s='r', t='l', sf=0.2, tf=0.8, pts=[(590, 442), (590, 298)])
    p.edge(kv, up, 'fmt (k)', 'ctrl', s='t', t='b')
    p.edge(nn, gb, 'n_a, in_hs, out_hs', 'ctrl', s='t', t='b')
    p.edge(gb, ob, 'buf_q', 'data', s='r', t='l', sf=0.5, tf=0.5)
    p.edge(ob, nn, 'out_ready_i (out_hs)', 'ctrl', s='b', t='r', sf=0.5, tf=0.5, pts=[(1190, 475)])
    p.note(140, 660, 1400, 70,
           'All counts are even (N, K, kv, LPB), so the buffer works in lane pairs; largest n = LPB - 2 + 16 lanes. Input ready '
           'depends combinationally on out_ready_i (llr_load\'s in_ready_o depends on its own state only). Input limit per '
           'codeword (m128, 1 beat / cycle) [calc]: fmt 0 1152, fmt 1 576, fmt 2 922 beats.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 10 llr_load
# ---------------------------------------------------------------------------
def lload():
    p = Page('10 llr_load', 'llr_load: LLR loader, saturation, column assembly, half credit (internal)',
             src(['rtl/l1/llr_load.sv', 'docs/spec/hierarchy.md 3.3', 'ip1_arch.md 4.2, 8.3'],
                 'P = Z = 128 (D 1), NB 72, W_CH 6 (CH 31), LPB 16 (top), BPC = Z / LPB = 8 beats per column, HAW 8. '
                 'Half h = codeword number mod 2: word h NB D + c D + b.'))
    p.group(140, 80, 1500, 600, 'llr_load', align='left')
    sa = p.box(230, 160, 240, 120, 'g_sat[i], i &lt; LPB<br>bsat = sat(x, CH) [W_CH]<br>boor[i] = x &gt; CH or x &lt; -CH',
               'dp')
    ps = p.box(230, 380, 260, 170, 'beat position, credit (reset)<br>kb_q [3], c_q [7], h_q<br>own_q, sat_q<br>'
               'free_q [2] (reset 2):<br>-1 claim (first beat of a cw)<br>+1 rel_i<br>in_ready_o = (own_q || free_q != 0)<br>'
               '&amp;&amp; (!col_last || stg_free)', 'ctrl')
    co = p.box(570, 160, 250, 120, 'col_q [Z*W_CH = 768]<br>column assembly<br>slot kb_q x LPB*W_CH', 'dp')
    sg = p.box(570, 420, 250, 100, 'g_dn (D &gt; 1 only): stg_q<br>word b lane u =<br>variable c Z + b + D u', 'dp')
    ws = p.box(920, 160, 270, 160, 'write stage (reset)<br>wv_q, wb_q<br>wbase_q [8], wlast_q, satcw_q<br>(enable at col_last)<br>'
               'wdone = wv_q &amp;&amp; wb_q = D - 1', 'ctrl')
    ev = p.box(920, 430, 270, 80, 'range_ev_o (reset):<br>in_hs &amp;&amp; boor != 0', 'ctrl')
    p.port(sa, 'in_data_i [LPB*8 = 128]', 'l', 0.5, 'data', length=170)
    p.port(ps, 'in_valid_i / in_ready_o', 'l', 0.3, 'ctrl', length=170)
    p.port(ps, 'rel_i', 'l', 0.75, 'status', length=170)
    p.port(ws, 'llr_wdata_o [P*W_CH = 768]<br>(g_d1: col_q)', 'r', 0.2, 'data', out=True, length=270)
    p.port(ws, 'llr_we_o, llr_waddr_o [8]', 'r', 0.5, 'ctrl', out=True, length=270)
    p.port(ws, 'rdy_o (wdone &amp;&amp; wlast_q),<br>sat_cw_o', 'r', 0.8, 'status', out=True, length=270)
    p.port(ev, 'range_ev_o', 'r', 0.5, 'status', out=True, length=270)
    p.edge(sa, co, 'bsat [LPB*W_CH = 96]', 'data', tf=(220 - 160) / 120.0)
    p.edge(sa, ps, 'boor (sat_q)', 'status', s='b', t='t', sf=0.3, tf=0.27)
    p.edge(sa, ev, 'boor', 'status', s='r', t='l', sf=0.85, tf=0.3, pts=[(520, 262), (520, 345), (890, 345),
                                                                       (890, 454)], lpos=0.6)
    p.edge(ps, co, 'kb_q (slot), in_hs', 'ctrl', s='r', t='b', sf=0.08, tf=0.28, pts=[(640, 394)], lpos=0.4)
    p.edge(co, sg, 'col_d (D &gt; 1)', 'data', s='b', t='t', sf=0.7, tf=0.7)
    p.edge(co, ws, 'col_q (D = 1)', 'data', tf=(220 - 160) / 160.0)
    p.edge(sg, ws, 'stg_q word wb_q', 'data', s='r', t='l', sf=0.5, tf=0.85, pts=[(865, 470), (865, 296)], lpos=0.3)
    p.edge(ps, ws, 'col_last, cw_last, h_q, c_q', 'ctrl', s='b', t='b', sf=0.7, tf=0.5,
           pts=[(412, 590), (1055, 590)], lpos=0.3)
    p.note(140, 700, 1500, 60,
           'A column\'s words are written from the cycle after its last beat (word b at last beat + 1 + b). rdy_o pulses with the '
           'last word write of a codeword (wdone &amp;&amp; wlast_q), sat_cw_o holds until the next rdy_o. Credit: the loader never '
           'writes a half the core still reads (core llr_rel_o after the last iteration-1 read).')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 11 out_pack
# ---------------------------------------------------------------------------
def opack():
    p = Page('11 out_pack', 'out_pack: hard RAM half -&gt; DDR byte image and status record (internal)',
             src(['rtl/l1/out_pack.sv', 'docs/spec/hierarchy.md 3.3', 'ip1_arch.md 4.5, 8.3'],
                 'P = Z = 128 (D 1), NB 72, MB 8, AW 32, LEN_W 32; PKW = max(Z, 64) = 128, CPB 1, NCH 2 chunks per column. '
                 'OB = N/8 = 1152 or K/8 = 1024 (out_info), OS = OB rounded up to 8.'))
    p.group(140, 80, 1580, 680, 'out_pack', align='left')
    rq = p.box(230, 160, 240, 130, 'record FIFO rq_q [2] (rec_t)<br>half, iters [6], ok, nunsat [11],<br>hchg [24], sat<br>'
               'rq_wp_q, rq_rp_q, rq_n_q (reset)', 'mem')
    rc = p.box(560, 150, 270, 160, 'record control (reset)<br>start_rec, act_q, pop<br>cmd_h_q, cmd_s_q (commands)<br>'
               'hph_q (hard phase)<br>sb_q (status beat)', 'ctrl')
    pt = p.box(560, 400, 270, 90, 'hp_q, sp_q [32]<br>start_i: load; pop: hp += OS,<br>sp += 8', 'dp')
    dn = p.box(560, 600, 270, 80, 'done_o: dcnt_q (reset)<br>out_en &amp;&amp; stat_en: 2nd wr_done_i', 'ctrl')
    ri = p.box(920, 150, 280, 160, 'read issue (reset)<br>wi_q, gw_q, iss_all_q, gi_done_q<br>rd_go; rv_q<br>'
               'rgl_q, rcc_q, rb_q (enable)<br>NW = NB D (or (NB-MB) D)', 'ctrl')
    cm = p.box(920, 400, 280, 90, 'cmd_addr_o = cmd_h_q ? hp_q : sp_q<br>cmd_bytes_o = OB or 8', 'bus')
    ur = p.box(1290, 150, 200, 100, 'g_rot (P = Z): u_unrot<br><b>cyc_shift</b> N Z, W 1,<br>PIPE 0, sh = un_sh_i', 'dp')
    pk = p.box(1290, 320, 200, 100, 'pk_q [PKW = 128]<br>pk_full_q, ch_q<br>(g_strided for P &lt; Z)', 'dp')
    ob = p.box(1290, 510, 200, 110, 'ob_q [64], ob_v_q<br>hard chunk (mv) or<br>status beat (mvs)', 'dp')

    p.port(rq, 'cw_done_i, st_half_i, st_iters_i [6], st_ok_i,<br>st_nunsat_i [11], st_hchg_i [24], st_sat_i', 'l', 0.5,
           'status', length=170)
    p.port(rc, 'out_en_i, stat_en_i,<br>out_info_i', 't', 0.3, 'ctrl', length=80)
    p.port(rc, 'hd_free_o (= pop)', 't', 0.8, 'status', out=True, length=80)
    p.port(pt, 'start_i, out_addr_i,<br>stat_addr_i [32]', 'l', 0.5, 'ctrl', length=430)
    p.port(ri, 'hd_re_o, hd_raddr_o [8],<br>un_a_o [7]', 't', 0.5, 'ctrl', out=True, length=80)
    p.port(ur, 'hd_rdata_i [P = 128],<br>un_sh_i [7]', 't', 0.5, 'data', length=80)
    p.port(cm, 'cmd_valid_o / cmd_ready_i,<br>cmd_addr_o [32], cmd_bytes_o [32]', 'b', 0.5, 'ctrl', out=True, length=300)
    p.port(ob, 'wd_data_o [64], wd_valid_o /<br>wd_ready_i', 'r', 0.5, 'data', out=True, length=210)
    p.port(dn, 'wr_done_i', 'l', 0.5, 'status', length=110)
    p.port(dn, 'done_o', 'b', 0.5, 'status', out=True, length=100)

    p.edge(rq, rc, 'hd (head record),<br>rq_n_q', 'ctrl', sf=0.3, tf=0.3)
    p.edge(rc, ri, 'act_q, hph_q', 'ctrl', sf=0.3, tf=0.3)
    p.edge(rc, pt, 'pop', 'ctrl', s='b', t='t', sf=0.3, tf=0.3)
    p.edge(rc, cm, 'cmd_h_q, cmd_s_q', 'ctrl', s='r', t='l', sf=0.85, tf=0.3, pts=[(870, 286), (870, 427)], lpos=0.3)
    p.edge(pt, cm, 'hp_q, sp_q', 'ctrl', s='r', t='l', sf=0.75, tf=0.75)
    p.edge(ri, ur, 'rv_q', 'ctrl', sf=0.3, tf=0.3)
    p.edge(ur, pk, 'colw [Z]', 'data', s='b', t='t')
    p.edge(ri, pk, 'rcc_q, rgl_q', 'ctrl', s='r', t='l', sf=0.8, tf=0.3, pts=[(1245, 278), (1245, 350)], lpos=0.5)
    p.edge(pk, ob, 'pk_q[64 ch_q +: 64]<br>(mv)', 'data', s='b', t='t')
    p.edge(rq, ob, 'hd.hchg, hd.nunsat, hd.sat, hd.ok, hd.iters (status beat)', 'data', s='b', t='b', sf=0.25, tf=0.5,
           pts=[(290, 720), (1390, 720)], lpos=0.3)
    p.edge(rc, ob, 'mvs (sb_q)', 'ctrl', s='b', t='l', sf=0.85, tf=0.3, pts=[(790, 543)], lpos=0.5)
    p.note(140, 790, 1580, 60,
           'Per record: hard command (out_en) then status command (stat_en), data beats in the same order. hd_free_o = pop: '
           'all commands accepted and the last beat in the output register. P = Z m128: one column = 2 beats, the next column\'s '
           'read in the cycle its last chunk moves (2 beats / 3 cycles [calc from the RTL structure, not measured]).')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 12 axil_slave
# ---------------------------------------------------------------------------
def axil():
    p = Page('12 axil_slave', 'axil_slave: AXI4-Lite channels -&gt; register strobes (shared by IP1 and IP3)',
             src(['rtl/l1/axil_slave.sv'], 'Copied unchanged from llm-pim-soc (originally pqc-ntt-ip). ADDR_W 12, DATA_W 32. '
                 'WSTRB, AWPROT, ARPROT ignored; responses always OKAY.'))
    p.group(140, 80, 1300, 520, 'axil_slave', align='left')
    aw = p.box(380, 140, 250, 80, 'AW buffer<br>aw_full_q, aw_addr_q [12]', 'bus')
    w = p.box(380, 260, 250, 80, 'W buffer<br>w_full_q, w_data_q [32]', 'bus')
    we = p.box(720, 190, 240, 90, 'wr_en = aw_full_q<br>&amp;&amp; w_full_q &amp;&amp; !bvalid_q', 'ctrl')
    b = p.box(1050, 190, 200, 90, 'B: bvalid_q<br>(set by wr_en)', 'bus')
    ar = p.box(380, 420, 250, 80, 'AR buffer<br>ar_full_q, ar_addr_q [12]', 'bus')
    re = p.box(720, 420, 240, 80, 'rd_en = ar_full_q<br>&amp;&amp; !rvalid_q', 'ctrl')
    r = p.box(1050, 410, 200, 100, 'R: rvalid_q,<br>rdata_q [32]<br>(captures rd_data_i)', 'bus')
    p.port(aw, 's_axi_awaddr_i [12], s_axi_awvalid_i<br>/ s_axi_awready_o', 'l', 0.5, 'ctrl', length=230)
    p.port(w, 's_axi_wdata_i [32], s_axi_wvalid_i<br>/ s_axi_wready_o', 'l', 0.5, 'data', length=230)
    p.port(ar, 's_axi_araddr_i [12], s_axi_arvalid_i<br>/ s_axi_arready_o', 'l', 0.5, 'ctrl', length=230)
    p.port(b, 's_axi_bvalid_o, s_axi_bresp_o [2]<br>/ s_axi_bready_i', 'r', 0.5, 'status', out=True, length=200)
    p.port(r, 's_axi_rdata_o [32], s_axi_rvalid_o,<br>s_axi_rresp_o / s_axi_rready_i', 'r', 0.5, 'data', out=True,
           length=200)
    p.port(we, 'wr_en_o, wr_addr_o [12],<br>wr_data_o [32]', 't', 0.5, 'ctrl', out=True, length=110)
    p.port(re, 'rd_en_o, rd_addr_o [12]', 'b', 0.3, 'ctrl', out=True, length=110)
    p.port(r, 'rd_data_i [32]', 'b', 0.5, 'data', length=100)
    p.edge(aw, we, 'aw_full_q', 'ctrl', tf=0.3)
    p.edge(w, we, 'w_full_q', 'ctrl', tf=0.75)
    p.edge(we, b, 'wr_en', 'ctrl')
    p.edge(b, we, 'bvalid_q', 'status', s='b', t='b', sf=0.5, tf=0.8, pts=[(1150, 310), (912, 310)])
    p.edge(ar, re, 'ar_full_q', 'ctrl')
    p.edge(re, r, 'rd_en', 'ctrl', tf=0.3)
    p.edge(r, re, 'rvalid_q', 'status', s='l', t='r', sf=0.8, tf=0.8)
    p.note(140, 640, 1300, 50,
           'Latency without backpressure: AW+W handshake c -&gt; wr_en_o in c+1 -&gt; BVALID in c+2; AR handshake c -&gt; rd_en_o in c+1 '
           '-&gt; RVALID in c+2. One B per write and one R per read, in request order.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 13 axi engines
# ---------------------------------------------------------------------------
def engines():
    p = Page('13 axi engines', 'axi_rd_eng and axi_wr_eng: AXI4 burst masters (shared by IP1 and IP3)',
             src(['rtl/l1/axi_rd_eng.sv', 'rtl/l1/axi_wr_eng.sv'],
                 'Copied unchanged from llm-pim-soc. Top values: DW 64, AW 32, IDW 6, LEN_W 32, MAX_BURST 16, OUTS 4, RD_FIFO = '
                 'MAX_BURST x OUTS = 64, WR_FIFO = 2 x MAX_BURST = 32; cfg_burst_i = cfg_outs_i = 0. INCR, SIZE 8 B, ID 0.'))
    p.group(240, 80, 1300, 330, 'axi_rd_eng', align='left')
    c = p.box(290, 140, 200, 100, 'command<br>act_q (owns a command)<br>reject: addr[2:0] != 0,<br>bytes 0, wrap past 2^AW', 'ctrl')
    bs = p.box(570, 140, 200, 100, 'burst split<br>blen = min(rem_q, blim_q,<br>beats to 4 KiB)<br>wa_q, rem_q', 'ctrl')
    ari = p.box(850, 140, 230, 100, 'AR issue<br>ar_go = act_q &amp;&amp; outs_q &lt; olim_q<br>&amp;&amp; space_q &gt;= blen<br>'
                'arvalid_q, araddr_q, arlen_q', 'bus')
    bi = p.box(850, 290, 230, 90, 'u_binfo<br>sync_fifo OUTS x 9<br>(burst info, RLAST check)', 'mem')
    rb = p.box(1170, 230, 220, 110, 'u_rbuf<br>sync_fifo FIFO_DEPTH x 65<br>{last, data [64]}<br>RREADY = not full', 'mem')
    p.port(c, 'cmd_valid_i, cmd_addr_i [32],<br>cmd_bytes_i [32], cmd_ready_o', 'l', 0.5, 'ctrl', length=230)
    p.port(ari, 'm_axi_ar*_o', 't', 0.5, 'ctrl', out=True, length=40)
    p.port(rb, 'm_axi_rdata_i [64], m_axi_rlast_i,<br>m_axi_rresp_i, m_axi_rvalid_i', 't', 0.5, 'data', length=110)
    p.port(rb, 'd_valid_o, d_data_o [64],<br>d_last_o, d_ready_i', 'r', 0.5, 'data', out=True, length=150)
    p.edge(c, bs, 'addr, beats', 'ctrl')
    p.edge(bs, ari, 'blen', 'ctrl')
    p.edge(ari, bi, 'push at AR', 'ctrl', s='b', t='t')
    p.edge(bi, rb, 'burst length', 'status', s='r', t='l', tf=0.8)
    p.edge(rb, ari, 'space_q += d_hs', 'status', s='l', t='r', sf=0.2, tf=0.75, pts=[(1125, 252), (1125, 215)], lpos=0.5)

    p.group(240, 470, 1300, 380, 'axi_wr_eng', align='left')
    wc = p.box(290, 530, 200, 90, 'command<br>act_q, wa_q, rem_q<br>(same reject rule)', 'ctrl')
    wb = p.box(290, 690, 200, 90, 'u_wbuf<br>sync_fifo FIFO_DEPTH x 64', 'mem')
    un = p.box(570, 690, 200, 90, 'unc_q<br>buffered beats not yet<br>given to an AW', 'ctrl')
    awi = p.box(570, 530, 230, 90, 'AW issue<br>aw_go = act_q &amp;&amp; outs_q &lt; olim_q<br>&amp;&amp; unc_q &gt;= blen', 'bus')
    wq = p.box(880, 530, 200, 90, 'u_wq<br>sync_fifo OUTS x 16<br>{len, strb}', 'mem')
    wch = p.box(1170, 525, 230, 100, 'W channel<br>wbeat_q, WLAST = last beat<br>WSTRB 0xFF, last beat of a<br>'
                'length not mult. of 8: partial', 'bus')
    bq = p.box(880, 700, 200, 80, 'u_bq<br>sync_fifo OUTS x 1<br>(last burst of a cmd)', 'mem')
    p.port(wc, 'cmd_valid_i, cmd_addr_i [32],<br>cmd_bytes_i [32], cmd_ready_o', 'l', 0.5, 'ctrl', length=230)
    p.port(wb, 'in_valid_i, in_data_i [64],<br>in_ready_o', 'l', 0.5, 'data', length=230)
    p.port(awi, 'm_axi_aw*_o', 't', 0.5, 'ctrl', out=True, length=40)
    p.port(wch, 'm_axi_wdata_o [64], m_axi_wstrb_o,<br>m_axi_wlast_o, m_axi_wvalid_o', 'r', 0.5, 'data', out=True, length=150)
    p.port(bq, 'm_axi_bresp_i, m_axi_bvalid_i<br>(m_axi_bready_o = 1)', 'r', 0.5, 'status', to=(1250, 740))
    p.edge(wc, awi, 'blen (burst split)', 'ctrl')
    p.edge(wb, un, 'in_hs', 'ctrl')
    p.edge(un, awi, 'unc_q', 'ctrl', s='t', t='b')
    p.edge(awi, wq, 'len, strb', 'ctrl')
    p.edge(awi, bq, 'push', 'ctrl', s='r', t='l', sf=0.85, tf=0.3, pts=[(840, 606), (840, 724)])
    p.edge(wq, wch, 'burst of an<br>accepted AW', 'ctrl', s='r', t='l')
    p.edge(wb, wch, 'W data [64]', 'data', s='b', t='b', sf=0.5, tf=110 / 230.0, pts=[(390, 820), (1280, 820)], lpos=0.3)
    p.note(240, 870, 1300, 80,
           'Status (both): busy_o, done_o (read: last beat handshake; write: B of the last burst (u_bq); or the reject cycle), '
           'stall_o, err_resp_o (RRESP / BRESP bit 1, sticky), err_cmd_o, err_clr_i. Read: AR only if the buffer can take the '
           'whole burst, so R never stalls. Write: AW only when the whole burst is buffered (store-and-forward). In the tops '
           'the descriptor check makes every command legal (TOP_ENGCMD otherwise).')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 14 ldpc_enc_top
# ---------------------------------------------------------------------------
def enc_top():
    p = Page('14 ldpc_enc_top', 'ldpc_enc_top: IP3 encoder top (instances, wiring, call control)',
             src(['rtl/l3/ldpc_enc_top.sv', 'docs/spec/ip3_arch.md 3.3, 6'],
                 'FCLK_MHZ 100, ADDR_W 12, IDW 6, MAX_BURST 16, OUTS 4, RD_FIFO 64, WR_FIFO 32, OFD 2, RG = Z / 64 = 2 (m128). '
                 'IS = K/8 = 1024 B, OB = N/8 = 1152 B, OS = OB rounded up to 8.'))
    p.group(140, 80, 1500, 620, 'ldpc_enc_top', align='left')
    ax = p.box(180, 120, 150, 90, 'u_axil<br><b>axil_slave</b><br>ADDR_W 12', 'bus')
    cs = p.box(180, 280, 170, 240, 'u_csr<br><b>ldpc_enc_csr</b><br>C_CHK 2<br><br>registers,<br>descriptor check,<br>'
               'call state, ERR,<br>counters<br>(page 15)', 'bus')
    cc = p.box(470, 110, 330, 130, 'call control (reset)<br>rcmd_q, wcmd_q, wn_q [16]<br>ndone_q [16], nin_q [29]<br>'
               'wptr_q [32] (+= OS per command)<br>call_end, rd_stall_ev', 'ctrl')
    rd = p.box(470, 400, 160, 90, 'u_rd<br><b>axi_rd_eng</b>', 'bus')
    co = p.box(760, 380, 220, 130, 'u_core<br><b>ldpc_enc_core</b><br>OFD 2, RG 2<br>(page 16)', 'dp')
    wr = p.box(1120, 400, 170, 90, 'u_wr<br><b>axi_wr_eng</b>', 'bus')
    p.port(ax, 's_axi_* (AXI4-Lite)<br>addr [12], data [32]', 'l', 0.5, 'data', length=150)
    p.port(rd, 'm_axi_r* data [64]<br>(m_axi_ar* out)', 'b', 0.5, 'data', length=220)
    p.port(wr, 'm_axi_w* data [64]<br>(m_axi_aw*, b*)', 'r', 0.5, 'data', out=True, length=300)
    p.port(cs, 'irq_o (done_sticky)', 'b', 0.3, 'status', out=True, length=190)
    p.edge(ax, cs, 'reg_we, reg_wa, reg_wd /<br>reg_re, reg_ra, reg_rd', 'ctrl', s='b', t='t', both=True)
    p.edge(cs, cc, 'start (v), busy, op_ncw [16],<br>op_out [32]', 'ctrl', s='r', t='l', sf=0.08,
           tf=0.7, pts=[(410, 299), (410, 201)], lpos=0.4)
    p.edge(cc, cs, 'call_end, wr_done (cw_done_i),<br>rd_stall_ev, wr_stall_ev,<br>rd/wr_resp_ev', 'status', s='b', t='r',
           sf=0.1, tf=0.35, pts=[(503, 364)], lpos=-0.5)
    p.edge(cc, rd, 'rcmd_q', 'ctrl', s='b', t='t', sf=0.3, tf=0.62)
    p.edge(cs, rd, 'op_in,<br>op_in_bytes [32]', 'ctrl', s='r', t='l', sf=(445 - 280) / 240.0, ldy=-22)
    p.edge(rd, co, 'rd_data [64]<br>(core_in_valid / ready)', 'data', tf=(445 - 380) / 130.0)
    p.edge(co, wr, 'cw_data [64],<br>cw_last', 'data', sf=(445 - 380) / 130.0)
    p.edge(cc, wr, 'wcmd_q, wptr_q [32],<br>cmd_bytes_i = OB', 'ctrl', s='r', t='t', sf=0.5, tf=0.5, pts=[(1205, 175)],
           lpos=0.7)
    p.edge(wr, cc, 'wr_done, stall_o', 'status', s='r', t='r', sf=0.25, tf=0.85, pts=[(1330, 422), (1330, 220)],
           lpos=0.5)
    p.edge(co, cc, 'core_in_ready (RD_STALL)', 'status', s='t', t='b', sf=0.5, tf=0.85, pts=[(870, 300), (750, 300)],
           lpos=0.0)
    p.note(140, 720, 1500, 60,
           'Call: start in v: read command (IN_ADDR, IS x NCW B) and the first write command from v+1; one write command per '
           'codeword (OUT_ADDR + OS k, OB B) as the engine takes them. End e = NCW-th write engine done_o (B of the codeword\'s '
           'last burst). Measured (top TB +MEAS, AXI latency 1, no stall): m128 NCW 64 CYCLES 9,372, interval 146.00 (ip3_arch.md 4.4).')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 15 ldpc_enc_csr
# ---------------------------------------------------------------------------
def enc_csr():
    p = Page('15 ldpc_enc_csr', 'ldpc_enc_csr: IP3 register file and call control (internal)',
             src(['rtl/l3/ldpc_enc_csr.sv', 'docs/spec/ip3_arch.md 6.1, 6.2'],
                 'ADDR_W 12, FCLK_MHZ 100, C_CHK 2, IS = K/8 = 1024, OS 1152. Same frame as ldpc_dec_csr (page 3); the IP1 '
                 'registers STAT_ADDR, ITER_MAX, FLAGS, HCHG_TH and the results do not exist here (read 0).'))
    p.group(140, 80, 1470, 580, 'ldpc_enc_csr', align='left')
    dec = p.box(180, 140, 190, 100, 'address decode<br>wr_hit / rd_hit: addr[31:8] = 0<br>wr_w / rd_w = addr[7:2]', 'bus')
    rg = p.box(450, 140, 230, 100, 'descriptor registers<br>in_r, out_r, ncw_r [32]', 'bus')
    la = p.box(780, 140, 250, 100, 'latched descriptor (acc, s)<br>op_in_addr_o, op_out_addr_o,<br>ncw_l', 'dp')
    ck = p.box(780, 320, 250, 130, 'check stage (s+1)<br>cmul(ncw_l, IS), cmul(ncw_l, OS)<br>in_end_q, out_end_q [33],<br>'
               'rng_ok_q, op_in_bytes_o', 'dp')
    st = p.box(1130, 140, 240, 130, 'call state<br>acc (s) = start_req &amp;&amp; idle<br>&amp;&amp; op 1<br>chk_q, ccnt_q; busy_q, done_q',
               'ctrl')
    er = p.box(1130, 330, 240, 100, 'err_q [ERR_W = 6] (W1C)<br>START_BUSY, BAD_OP, BAD_DESC,<br>MISALIGN, RD_RESP, WR_RESP',
               'ctrl')
    cn = p.box(780, 500, 250, 100, 'counters (s+1 .. e)<br>cyc_q [64], rdst_q, wrst_q,<br>ops_q, ndone_q', 'ctrl')
    rm = p.box(180, 470, 190, 110, 'read mux<br>ID 0x4C45_0001, CONFIG,<br>CODE_ID, CODE_HASH,<br>all registers', 'bus')
    p.port(dec, 'wr_en_i, wr_addr_i [12],<br>wr_data_i [32]', 'l', 0.4, 'ctrl', length=150)
    p.port(rm, 'rd_en_i, rd_addr_i [12]', 'l', 0.3, 'ctrl', length=150)
    p.port(rm, 'rd_data_o [32]', 'l', 0.75, 'data', out=True, length=150)
    p.port(st, 'start_o (v), busy_o,<br>done_sticky_o', 'r', 0.3, 'ctrl', out=True, length=260)
    p.port(st, 'call_end_i', 'r', 0.75, 'status', length=260)
    p.port(la, 'op_in_addr_o, op_out_addr_o [32], op_ncw_o [16]', 't', 0.5, 'ctrl', out=True, to=(1640, 100),
           pts=[(905, 100)])
    p.port(ck, 'op_in_bytes_o [32]', 'b', 0.3, 'ctrl', out=True, to=(1640, 470), pts=[(855, 470)])
    p.port(er, 'rd_resp_ev_i, wr_resp_ev_i', 'r', 0.5, 'status', length=260)
    p.port(cn, 'cw_done_i, rd_stall_ev_i, wr_stall_ev_i', 'r', 0.5, 'status', length=600)
    p.edge(dec, rg, 'wr_hit, wr_w,<br>wr_data', 'ctrl')
    p.edge(dec, st, 'ctrl_wr, start_req, op', 'ctrl', s='t', t='t', pts=[(275, 118), (1180, 118)], tf=50 / 240.0,
           lpos=0.4)
    p.edge(rg, la, 'at acc', 'data')
    p.edge(la, ck, 'ncw_l, op_*_addr', 'data', s='b', t='t', sf=0.7, tf=0.7)
    p.edge(ck, st, 'desc_ok,<br>al_ok (v)', 'status', s='r', t='l', sf=0.15, tf=0.75, pts=[(1090, 340), (1090, 238)])
    p.edge(st, er, 'START_BUSY, BAD_OP,<br>BAD_DESC, MISALIGN', 'ctrl', s='b', t='t', sf=0.6, tf=0.6)
    p.edge(st, cn, 'busy: count,<br>acc: clear', 'ctrl', s='l', t='r', sf=0.95, pts=[(1060, 263), (1060, 530)],
           tf=0.3, lpos=0.75)
    p.edge(cn, rm, 'all registers', 'data', s='l', t='r', sf=0.6, tf=0.6, pts=[(700, 560), (700, 536)])
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 16 ldpc_enc_core
# ---------------------------------------------------------------------------
def enc_core():
    p = Page('16 ldpc_enc_core', 'ldpc_enc_core: IP3 stream core (internal)',
             src(['rtl/l2/ldpc_enc_core.sv', 'docs/spec/ip3_arch.md 3.2, 4'],
                 'm128: K 8192, KB = K/64 = 128, NI = NB - MB = 64 columns, BPC = Z/64 = 2 (g_wide), RG 2, NPB = ceil(MB Z / 64) '
                 '= 16, OFD 2. Cycle per codeword KB G + RG + NPB = 146 [calc, measured equal]. Latency input beat -&gt; output 1.'))
    p.group(140, 80, 1500, 600, 'ldpc_enc_core', align='left')
    asm = p.box(230, 160, 270, 130, 'column assembly g_wide (Z &gt;= 64)<br>g_stage: stage_q [Z-64 = 64]<br>bc_q (reset)<br>'
                'col_go = in_hs &amp;&amp; bc_q = BPC-1', 'dp')
    col = p.box(640, 160, 220, 130, 'column register<br>col_v_q, cc_q [6] (reset)<br>col_q [Z = 128],<br>col_c_q [CCW = 6]',
                'dp')
    st = p.box(230, 400, 300, 140, 'state st_q (reset)<br>S_IN: take KB beats (ib_q [8])<br>S_WAIT: until last_col<br>'
               'S_PAR: push NPB beats (pb_q [4])<br>in_ready_o = S_IN &amp;&amp; FIFO room', 'ctrl')
    ac = p.box(1020, 160, 200, 130, 'u_acc <b>enc_acc</b><br>RG 2 (page 17)<br>LATENCY RG', 'dp')
    ps = p.box(1000, 400, 240, 100, 'parity beat select<br>pbeat = p_pad[64 pb_q +: 64]', 'dp')
    ff = p.box(1320, 300, 220, 120, 'u_of <b>sync_fifo</b><br>W 65 {last, data}, DEPTH OFD 2<br>push: in_hs or S_PAR', 'mem')
    p.port(asm, 'in_data_i [64]', 'l', 0.4, 'data', length=170)
    p.port(st, 'in_valid_i / in_ready_o', 'l', 0.4, 'ctrl', length=170)
    p.port(ff, 'out_data_o [64], out_last_o,<br>out_valid_o / out_ready_i', 'r', 0.5, 'data', out=True, length=180)
    p.edge(asm, col, 'col_d<br>[Z = 128]', 'data')
    p.edge(col, ac, 'col_v_q, col_c_q,<br>col_q [128]', 'data')
    p.edge(ac, ps, 'p_o [MB*Z = 1024]', 'data', s='b', t='t')
    p.edge(ac, st, 'last_col (last_o)', 'status', s='b', t='r', sf=0.2, tf=0.3, pts=[(1060, 330), (590, 330), (590, 442)],
           lpos=-0.3)
    p.edge(ps, ff, 'pbeat [64], last<br>(pb_q = NPB-1)', 'data', s='r', t='b', sf=0.5, tf=0.3, pts=[(1386, 450)], lpos=-0.3)
    p.edge(asm, ff, 'information beat in_data_i [64] (pass-through)', 'data', s='t', t='t', sf=0.2, tf=0.5,
           pts=[(278, 130), (1430, 130)], lpos=0.0)
    p.edge(st, ps, 'pb_q, S_PAR', 'ctrl', s='r', t='l', sf=0.7, tf=0.6)
    p.edge(ff, st, 'f_in_ready', 'status', s='b', t='b', sf=0.8, tf=0.5, pts=[(1496, 600), (380, 600)], lpos=0.3)
    p.note(140, 700, 1500, 60,
           'Z &lt; 64 (g_narrow, s32 / t8): a beat holds G = 64/Z columns, bv_q, g_q and bq_q release them one per cycle (beat '
           'per G cycles). No framing: the core counts KB beats per codeword. PAR does not take new input (order kept, lam held).')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 17 enc_acc
# ---------------------------------------------------------------------------
def enc_acc():
    p = Page('17 enc_acc', 'enc_acc: lambda accumulation and parity network (internal)',
             src(['rtl/l1/enc_acc.sv', 'docs/spec/ip3_arch.md 3.1', 'code.md 2.3'],
                 'm128: MB 8, NB 72, Z 128, NI 64, RG 2 -&gt; NR = MB / RG = 4 shifters; group g = rows g NR .. g NR + NR - 1. '
                 'Dual-diagonal structure, S[0][NI] &gt;= 0 and the p0 column sum checked at elaboration.'))
    p.group(140, 80, 1500, 560, 'enc_acc', align='left')
    ph = p.box(230, 380, 250, 130, 'g_ph (RG &gt; 1): act_q, ph_q<br>(reset)<br>upd = col_v_i || act_q<br>grp = act_q ? ph_q : 0',
               'ctrl')
    sh = p.box(560, 160, 280, 150, 'g_sh[k].u_rot <b>cyc_shift</b><br>x NR (4): N Z, W 1, PIPE 0<br>'
               'sh = SHIFT[grp NR + k][col_c_i]<br>ren: shift &gt;= 0', 'dp')
    lam = p.box(930, 160, 240, 150, 'g_row[r]: lam_q [MB] x [Z]<br>(enable upd &amp;&amp; grp = r / NR)<br>col 0: lam = rot<br>'
                'else lam ^= rot', 'dp')
    pn = p.box(1240, 160, 230, 150, 'parity network (comb.)<br>p0 = XOR of lam_q<br>pk[k] = pk[k-1] ^ lam_q[k-1]<br>'
               '^ rotc(p0, SHIFT[k-1][NI])', 'dp')
    la = p.box(930, 400, 240, 90, 'last_o = upd &amp;&amp; grp = RG-1<br>&amp;&amp; col_c_i = NI-1', 'ctrl')
    p.port(sh, 'col_i [Z = 128]', 'l', 0.3, 'data', length=420)
    p.port(sh, 'col_c_i [CCW = 6]', 'l', 0.7, 'ctrl', length=420)
    p.port(ph, 'col_v_i', 'l', 0.5, 'ctrl', length=90)
    p.port(pn, 'p_o [MB*Z = 1024]<br>{p7 .. p1, p0}', 'r', 0.5, 'data', out=True, length=130)
    p.port(la, 'last_o', 'r', 0.5, 'status', out=True, length=430)
    p.edge(ph, sh, 'upd, grp', 'ctrl', s='t', t='b', sf=0.8, tf=0.2)
    p.edge(sh, lam, 'rot[k] [Z]', 'data')
    p.edge(lam, pn, 'lam_q', 'data')
    p.edge(ph, lam, 'upd, grp', 'ctrl', s='r', t='b', sf=0.3, tf=0.3, pts=[(1002, 419)], lpos=-0.3)
    p.edge(ph, la, 'upd, grp', 'ctrl', s='r', t='l', sf=0.75, tf=0.6, pts=[(900, 477), (900, 454)], lpos=-0.3)
    p.note(140, 660, 1500, 60,
           'A column taken in cycle t updates group 0 at the end of t and group g at the end of t + g; p_o is the parity from '
           'the cycle after last_o until the next column 0 (LATENCY = RG). col_c_i and col_i hold RG cycles (ENC_RATE check). '
           'ENC_LASTROW (simulation) checks the last base row after last_o.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 18 L0 leaves
# ---------------------------------------------------------------------------
def leaves():
    p = Page('18 L0 leaves', 'cyc_shift, popcnt, sync_fifo, ram_sdp, dec_rom (internal)',
             src(['rtl/l0/cyc_shift.sv', 'rtl/l0/popcnt.sv', 'rtl/l0/sync_fifo.sv', 'rtl/l0/ram_sdp.sv', 'rtl/l0/dec_rom.sv'],
                 'sync_fifo and ram_sdp copied unchanged from llm-pim-soc. No backpressure in cyc_shift / popcnt / dec_rom '
                 '(fixed latency). Data registers enable only, valid bits reset.'))
    # cyc_shift
    p.group(140, 80, 1500, 190, 'cyc_shift (N, W, SRC2, PIPE): q lane i = src lane (i + sh_i) mod N, LATENCY = PIPE',
            align='left')
    s0 = p.box(240, 130, 170, 90, 'src = (SRC2 &amp;&amp; sel2_i)<br>? d2_i : d_i', 'dp')
    s1 = p.box(470, 130, 200, 90, 'stages 0 .. MID-1<br>s1[k+1] = sh_i[k] ?<br>rot(s1[k], 2^k) : s1[k]', 'dp')
    mr = p.box(730, 130, 200, 90, 'g_mid (PIPE 2):<br>v_q, d_q, sh_q<br>MID = ceil(LZ/2)', 'dp')
    s2 = p.box(990, 130, 200, 90, 'stages MID .. LZ-1<br>(shift bits m_sh)', 'dp')
    oq = p.box(1250, 130, 200, 90, 'g_out (PIPE &gt;= 1):<br>v_q, q_q', 'dp')
    p.port(s0, 'd_i, d2_i [N*W],<br>sel2_i, sh_i, valid_i', 'l', 0.5, 'data', length=160)
    p.port(oq, 'q_o [N*W],<br>valid_o', 'r', 0.5, 'data', out=True, length=150)
    for a, b in ((s0, s1), (s1, mr), (mr, s2), (s2, oq)):
        p.edge(a, b, '', 'data')
    # popcnt
    p.group(140, 300, 720, 190, 'popcnt (N, PIPE): cnt = ones of x_i, CW = clog2(N+1), LATENCY = PIPE', align='left')
    h = p.box(300, 350, 220, 90, 'g_half (PIPE 2): lo_q, hi_q<br>(halves N/2, N - N/2), v_q', 'dp')
    o = p.box(590, 350, 200, 90, 'g_out (PIPE &gt;= 1):<br>v_q, c_q [CW]', 'dp')
    p.port(h, 'x_i [N], valid_i', 'l', 0.5, 'data', length=120)
    p.port(o, 'cnt_o [CW],<br>valid_o', 'b', 0.5, 'data', out=True, length=40)
    p.edge(h, o, 'm_cnt', 'data')
    # sync_fifo
    p.group(920, 300, 720, 190, 'sync_fifo (W, DEPTH): FWFT valid/ready', align='left')
    m = p.box(1120, 340, 220, 110, 'mem [DEPTH] x W<br>wptr_q, rptr_q, level_q<br>(reset)<br>in_ready_o = level != DEPTH', 'mem')
    p.port(m, 'in_valid_i, in_data_i [W]<br>/ in_ready_o', 'l', 0.5, 'data', length=180)
    p.port(m, 'out_data_o [W], out_valid_o<br>/ out_ready_i, level_o', 'r', 0.5, 'data', out=True, length=150)
    # ram_sdp
    p.group(140, 520, 720, 210, 'ram_sdp (W, DEPTH, RD_LAT): one write, one read port, read-first', align='left')
    rm = p.box(360, 570, 190, 110, 'mem [DEPTH] x W<br>rd_q (enable re_i)<br>no reset, no init', 'mem')
    l2 = p.box(620, 580, 190, 90, 'g_lat2 (RD_LAT 2):<br>re_q, out_q', 'dp')
    p.port(rm, 'we_i, waddr_i, wdata_i [W],<br>re_i, raddr_i', 'l', 0.5, 'data', length=200)
    p.port(l2, 'rdata_o [W]', 'b', 0.5, 'data', out=True, length=40)
    p.edge(rm, l2, 'rd_q', 'data')
    # dec_rom
    p.group(920, 520, 720, 210, 'dec_rom (IDX_W + ldpc_code_pkg): LATENCY 1, LUT ROM', align='left')
    tb = p.box(990, 570, 240, 120, 'rd_tab [E], wr_tab [E], un_tab [NB]<br>from RD_* / WR_* / UNL_SH<br>(generated package)',
               'mem')
    rq = p.box(1280, 570, 160, 120, 'rd_q, wr_q, un_q<br>(registered,<br>no reset)<br>outside the table: 0', 'dp')
    p.port(tb, 'rd_a_i, wr_a_i [EW = 9], un_a_i [7]', 'b', 0.5, 'ctrl', length=50)
    p.port(rq, 'rd_col_o, rd_shf_o, rd_shr_o, rd_fst_o,<br>wr_col_o, wr_rpos_o, wr_noth_o,<br>wr_ol_o, wr_osh_o, un_sh_o', 'r',
           0.5, 'data', out=True, length=200)
    p.edge(tb, rq, 'entries', 'data')
    p.note(140, 750, 1500, 60,
           'Uses: cyc_shift = core read shifter (N P, W W_A, SRC2, PIPE SH_PIPE), core write rotator (P &lt; Z), et_unit rotators and '
           'out_pack unload rotator (W 1), enc_acc row shifters (N Z, W 1, PIPE 0). popcnt = et_unit u_pc (N P) and u_ns (N Z). '
           'sync_fifo = top sat FIFO, engines, encoder output FIFO. ram_sdp = the five core RAMs.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# IP5 channel emulator (pages 19 .. 22) and the FER loop (pages 23 .. 28)
# ---------------------------------------------------------------------------
SRC2 = 'RTL of 2026-12-09 (N4-12 / N4-14 G4)'


def src2(files, extra=''):
    return 'Source: %s, %s.%s' % (', '.join(files), SRC2, (' ' + extra) if extra else '')


# ---------------------------------------------------------------------------
# 19 chan_emu_core
# ---------------------------------------------------------------------------
def ce_core():
    p = Page('19 chan_emu_core', 'chan_emu_core: IP5 channel emulator stream core (instances, wiring, control)',
             src2(['rtl/l2/chan_emu_core.sv', 'docs/spec/ip5_arch.md 3.5, 4'],
                  'Default G 10, WPS 4, OFD 16: NW = 2 G = 20, XL = NW / WPS + 1 = 6, LL = 7, PL = XL + LL = 13, R = 10 / G = 1, '
                  'BW = 64 + G - 1 = 73; m128 N = 9216: NOB 144, NQB 922, NGR 922.'))
    g = p.group(140, 80, 1500, 520, 'chan_emu_core', align='left')
    ctl = p.box(200, 130, 380, 140, 'issue control (reset)<br>nb_q [7], ibc_q [8], rem_q [14], ipc_q [1], ifl_q [5],<br>'
                'nst_v_q<br>have = nb_q != 0 &amp;&amp; (nb_q &gt;= G || nb_q = rem_q)<br>cred = f_level + ifl_q + push_i &lt;= OFD<br>'
                'iss = have &amp;&amp; (!first || nst_v_q) &amp;&amp; cred', 'ctrl')
    xo = p.box(680, 140, 200, 110, 'u_xo <b>xo_gen</b><br>NW 20, WPS 4<br>LATENCY XL = 6<br>(page 20)', 'dp')
    ln = p.box(980, 140, 190, 110, 'g_lane[l].u_ln x G (10)<br><b>ce_lane</b><br>LATENCY LL = 7<br>(page 21)', 'dp')
    pk = p.box(1260, 140, 140, 110, 'pack<br>R = 1: beat [60] = G x [6]<br>(R &gt; 1: pk_q, opc_q)', 'dp')
    of = p.box(1480, 140, 140, 110, 'u_of<br><b>sync_fifo</b><br>W 61, DEPTH OFD 16<br>{dlast_p, beat}', 'mem')
    bb = p.box(200, 340, 200, 90, 'bit buffer<br>bb_q [BW = 73]<br>(enable: iss, in_hs)', 'dp')
    sb = p.box(200, 490, 1160, 80, 'sideband delay line: dd[0 .. PL], dv_q [PL:1] (reset)<br>dd[k] = {last, push, lane mask [G], bits [G]} '
               '[DW = 2 G + 2 = 22]; PL = 13 stages, advance with dv_q[k-1] (stage 1: iss)', 'dp')
    st = p.box(680, 340, 200, 70, 'nst_q [128]<br>frame state buffer (1 entry)', 'dp')
    p.port(bb, 'in_valid_i, in_data_i [64]', 'l', 0.4, 'data', length=150)
    p.port(ctl, 'in_ready_o, st_ready_o', 'l', 0.4, 'ctrl', out=True, length=150)
    p.port(ctl, 'idle_o', 't', 0.15, 'status', out=True, length=50)
    p.port(st, 'st_valid_i, st_i [128]', 'r', 0.5, 'data', length=760)
    p.port(ln, 'cfg_npt_i [6], cfg_ob_i [2],<br>cfg_sof_i [24]', 't', 0.25, 'ctrl', length=40)
    p.port(ln, 'tw_en_i, tw_s_i [3],<br>tw_j_i [6], tw_d_i [32]', 't', 0.8, 'ctrl', length=40)
    p.port(of, 'out_valid_o,<br>out_data_o [64],<br>out_last_o', 'r', 0.3, 'data', out=True, length=130)
    p.port(of, 'out_ready_i', 'r', 0.8, 'ctrl', length=120)
    p.edge(ctl, xo, 'iss (adv_i),<br>iss &amp;&amp; first (ld_i)', 'ctrl')
    p.edge(st, xo, 'ld_st_i [128]', 'data', s='t', t='b')
    p.edge(ctl, st, 'st_hs, iss &amp;&amp; first', 'ctrl', s='b', t='l', sf=0.85, lpos=0.6)
    p.edge(ctl, bb, 'iss, gv, in_hs, nb_a', 'ctrl', s='b', t='t', sf=0.15, tf=0.285)
    p.edge(xo, ln, 'w_o<br>[NW*32 = 640]', 'data', sf=0.3, tf=0.3)
    p.edge(xo, ln, 'wv_o', 'ctrl', sf=0.8, tf=0.8)
    p.edge(ln, pk, 'q_o [6] x G<br>(masked dmsk_p)', 'data')
    p.edge(pk, of, 'beat [60],<br>dlast_p', 'data')
    p.edge(bb, sb, 'dd[0]', 'status', s='b', t='t', sf=0.5, tf=0.087)
    p.edge(sb, ln, 'dbit_x = dd[XL] bits [G]', 'status', s='t', t='b', sf=0.754, tf=0.5, lpos=0.6)
    p.edge(sb, pk, 'dmsk_p, dpush_p, dlast_p = dd[PL]', 'status', s='t', t='b', sf=0.974, tf=0.5, lpos=0.4, ldy=-60)
    p.edge(sb, of, 'f_push = dv_q[PL] &amp;&amp; dpush_p', 'ctrl', s='r', t='b', sf=0.5, tf=0.5, pts=[(1550, 530)], lpos=-0.4)
    p.edge(of, ctl, 'f_level [5] (credit)', 'status', s='t', t='t', sf=0.5, tf=0.5, pts=[(1550, 92), (390, 92)], lpos=0.0)
    p.note(140, 620, 1500, 75,
           'Group = G cells (bits) issued per cycle; cell l of a group takes r1 = w_o[64 l +: 32] and u = w_o[64 l + 32 +: 32] XL cycles '
           'after the issue (the bit comes from dd[XL]). No stall inside the pipeline: a group that pushes a beat is issued only if '
           'f_level + ifl_q + 1 &lt;= OFD (full rate needs OFD &gt;= PL + 2 = 15 for R = 1). Cycles per codeword NGR = ceil(N / G) '
           '(m128 G 10: 922) and LAT0 = R + PL + 1 = 15 are [calc = measured], ip5_arch.md 4, 6.2. cfg_* and tw_* only while idle_o = 1.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 20 xo_gen
# ---------------------------------------------------------------------------
def xo_page():
    p = Page('20 xo_gen', 'xo_gen: xoshiro128** word generator, NW words per advance (internal)',
             src2(['rtl/l0/xo_gen.sv', 'docs/spec/ip5_arch.md 3.1'],
                  'NW 20 (G 10), WPS 4: NST = NW / WPS = 5 stages, LATENCY = NST + 1 = 6. State {s[3], s[2], s[1], s[0]} as rng_t.s.'))
    p.group(140, 80, 1500, 560, 'xo_gen', align='left')
    mx = p.box(205, 150, 150, 70, 'base [128]<br>= ld_i ? ld_st_i : st_q', 'dp')
    jt = p.box(440, 150, 240, 70, 'next state (comb.)<br>nxt[i] = ^(base &amp; J[i])<br>J = step^NW, jmat at elaboration', 'dp')
    sq = p.box(770, 150, 160, 70, 'st_q [128]<br>(enable: adv_i, ld_i)', 'dp')
    p.port(mx, 'ld_st_i [128]', 'l', 0.3, 'data', length=140)
    p.port(mx, 'ld_i', 'l', 0.75, 'ctrl', length=140)
    p.edge(mx, jt, 'base [128]', 'data')
    p.edge(jt, sq, 'nxt [128]', 'data')
    p.edge(sq, mx, 'st_q [128] (recurrence)', 'data', s='t', t='t', pts=[(850, 112), (280, 112)], lpos=0.0)
    stg = []
    for k in range(5):
        if k == 0:
            t = 'g_st[0]<br>sin = base<br>WPS (4) steps<br>sx_q[0] [128]<br>s1_q[0] [WPS*32]'
        else:
            t = 'g_st[%d]<br>sin = sx_q[%d]<br>WPS (4) steps<br>sx_q[%d] [128]<br>s1_q[%d] += WPS x [32]' % (k, k - 1, k, k)
        stg.append(p.box(205 + 200 * k, 330, 140, 100, t, 'dp'))
    p.edge(mx, stg[0], 'sin = base', 'data', s='b', t='t')
    for a, b in zip(stg, stg[1:]):
        p.edge(a, b, 'sx_q [128],<br>s1_q', 'data')
    sc = p.box(1260, 330, 220, 100, 'scrambler (one per word)<br>w_q[t] = scr(s1_q[NST-1][t])<br>t = 0 .. NW-1<br>scr(s) = ((s * 5) rotl 7) * 9', 'dp')
    p.edge(stg[4], sc, 's1_q[NST-1]<br>[NW*32 = 640]', 'data')
    p.port(sc, 'w_o [NW*32 = 640]<br>(word t = w_o[32 t +: 32])', 'r', 0.5, 'data', out=True, length=110)
    ct = p.box(205, 510, 620, 90, 'ven = {v_q, adv_i}<br>v_q [NST:1], wv_q (reset); stage k computes when ven[k]<br>LATENCY = NST + 1 = 6', 'ctrl')
    p.port(ct, 'adv_i', 'l', 0.5, 'ctrl', length=60)
    p.port(ct, 'wv_o', 'b', 0.9, 'ctrl', out=True, length=30)
    p.edge(ct, stg[2], 'ven[k] enables stage k<br>(k = 0 .. NST-1)', 'ctrl', s='t', t='b', sf=0.76, tf=0.5, lpos=-0.2)
    p.edge(ct, sc, 'ven[NST]', 'ctrl', s='r', t='b', sf=0.5, tf=0.5, pts=[(1370, 555)], lpos=-0.3)
    p.note(1000, 140, 500, 130,
           'Recurrence and word path are separate: st_q <- J * base is one flat XOR tree (J has 7,442 ones, at most 70 per row: LUT6 '
           'tree depth 3, [calc] ip5calc.txt via ip5_arch.md 3.1), while the NW words come from NST stages of WPS steps each. '
           'Simulation checks XO_X (X on ld_i / adv_i) and XO_NOLD (advance before the first load). st_q has no reset: the caller loads '
           'a state for every frame.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 21 ce_lane
# ---------------------------------------------------------------------------
def ce_lane_page():
    p = Page('21 ce_lane', 'ce_lane: one channel-emulator lane, cell (bit, r1, u) -> grid region q (internal)',
             src2(['rtl/l1/ce_lane.sv', 'rtl/l0/ce_state.sv', 'docs/spec/ip5_arch.md 3.2, 3.4'],
                  'LATENCY 7, one cell per cycle, no stall. Stage k reads memory k-1 and decides bit 6-k of q (6-step binary search).'))
    p.group(140, 80, 1500, 700, 'ce_lane', align='left')
    us = p.box(200, 150, 170, 90, 'u_st <b>ce_state</b> (comb.)<br>s0 [3] = sof[3 {bit, idx} +: 3]<br>idx from r1_top [1:0], ob', 'dp')
    tm = p.box(200, 330, 1080, 90, 'u_tm <b>ce_tmem</b> NS 8 (page 22): six ram_sdp, memory k = 8 &lt;&lt; k words x 32 bit '
               '(k = 0 .. 5), registered read (RD_LAT 1)<br>read port k: re[k], rs[k] = state [3], rm[k] = decided q bits', 'mem')
    stg = []
    for k in range(1, 7):
        step = 1 << (6 - k)
        jt = 'j = q_q + %d' % (step - 1) if step > 1 else 'j = q_q'
        stg.append(p.box(200 + 190 * (k - 1), 500, 130, 110,
                         'S%d (c + %d)<br>regs u_q, s_q, q_q<br>%s<br>take = j &lt; npt<br>&amp;&amp; u_q &gt;= rd[%d]' % (k, k, jt, k - 1), 'dp'))
    out = p.box(1400, 500, 150, 100, 'qo_q [6], qv_q<br>(registered, cycle c + 7)', 'dp')
    p.port(us, 'in_v_i', 'l', 0.2, 'ctrl', length=60)
    p.port(us, 'bit_i, r1_i [32]<br>(only [31:30] used)', 't', 0.5, 'data', length=60)
    p.port(us, 'cfg_ob_i [2], cfg_sof_i [24]', 'r', 0.5, 'ctrl', length=190)
    p.port(stg[0], 'u_i [32]', 'b', 0.3, 'data', length=50)
    p.port(stg[2], 'cfg_npt_i [6] (all stages)', 'b', 0.5, 'ctrl', length=50)
    p.port(tm, 'tw_en_i, tw_s_i [3], tw_j_i [6],<br>tw_d_i [32]', 'r', 0.5, 'ctrl', length=200)
    p.port(out, 'q_o [6], q_v_o', 'r', 0.5, 'data', out=True, length=90)
    p.edge(us, tm, 'rs[0] = s0, re[0] = in_v_i,<br>rm[0] = 0', 'ctrl', s='b', t='t', sf=0.5, tf=(285 - 200) / 1080.0, lpos=0.0)
    p.edge(us, stg[0], 's0 [3], u_i, q = 0', 'data', s='l', t='l', sf=0.75, tf=0.5, pts=[(170, 218), (170, 555)], lpos=0.0)
    for i in range(6):
        x = 200 + 190 * i
        p.edge(tm, stg[i], 'rd[%d] [32]' % i, 'data', s='b', t='t', sf=(x + 39 - 200) / 1080.0, tf=0.3)
    for i in range(5):
        x = 200 + 190 * i
        p.edge(stg[i], tm, 're, rs, rm [%d]' % (i + 1), 'ctrl', s='t', t='b', sf=0.72, tf=(x + 94 - 200) / 1080.0)
        p.edge(stg[i], stg[i + 1], 'u, s, qn', 'data')
    p.edge(stg[5], out, 'qn[6], v_q[6]', 'data')
    p.note(200, 690, 1080, 60,
           'Cycle c: ce_state, read memory 0. Cycle c + k (k = 1 .. 5): compare u with the word of memory k-1, read memory k at {s, q bits}. '
           'Cycle c + 6: last compare. q_v_o at c + 7. qn[k] = take ? q_q + 2^(6-k) : q_q. Exact count when T[s][0 .. npt-1] is non-decreasing. '
           'Reset: only the valid pipeline v_q, qv_q.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 22 ce_tmem
# ---------------------------------------------------------------------------
def ce_tmem_page():
    p = Page('22 ce_tmem', 'ce_tmem: sampling table T[s][j] of one lane, split by binary-search stage (internal)',
             src2(['rtl/l0/ce_tmem.sv', 'docs/spec/ip5_arch.md 3.3'],
                  'NS 8 (SW = 3): memory k holds NS * 2^k words of 32 bit; 8 + 16 + 32 + 64 + 128 + 256 = 504 words = 16,128 bit [calc]. '
                  'Contents are not reset.'))
    p.group(140, 80, 1500, 660, 'ce_tmem', align='left')
    dc = p.box(200, 260, 270, 240, 'write decode + write bus (comb.)<br>j1 = wj_i + 1 [7]<br>tz = ctz(j1) (6 if none)<br>wm = j1 &gt;&gt; (tz + 1) [6]<br>'
               'we[k] = we_i &amp;&amp; tz = 5 - k<br>&amp;&amp; ws_i &gt;&gt; SW = 0<br>wa[k] = {ws_i[SW-1:0], wm[k-1:0]}<br>wdata = wd_i [32] (all)', 'ctrl')
    p.port(dc, 'we_i, ws_i [3], wj_i [6]', 'l', 0.3, 'ctrl', length=130)
    p.port(dc, 'wd_i [32]', 'l', 0.75, 'data', length=130)
    for k in range(6):
        y = 130 + 100 * k
        m = p.box(720, y, 230, 80, 'g_m[%d].u_ram <b>ram_sdp</b><br>W 32, DEPTH NS &lt;&lt; %d = %d, RD_LAT 1' % (k, k, 8 << k), 'mem')
        p.edge(dc, m, 'we[%d], wa, wd_i' % k, 'ctrl', s='r', t='l', sf=0.08 + 0.16 * k, tf=0.5, lpos=0.7)
        if k == 0:
            rin = 're_i[0], rs_i[2:0]'
        else:
            rin = 're_i[%d], rs_i[%d:%d], rm_i[%d:%d]' % (k, 3 * k + 2, 3 * k, 6 * k + k - 1, 6 * k)
        p.port(m, rin, 'r', 0.3, 'ctrl', length=240)
        p.port(m, 'rd_o[%d:%d]' % (32 * k + 31, 32 * k), 'r', 0.75, 'data', out=True, length=240)
    p.note(180, 540, 400, 170,
           'Stage k of the 6-step search probes only grid indices j with j + 1 = an odd multiple of 2^(5-k) (stage 0: j = 31; stage 1: 15, 47; '
           '... stage 5: the even j), so a state\'s 63 entries are split over six memories. Read address of port k = {state, m} with '
           'm = the k bits of q already decided (MSB first). j = 63 and s &gt;= NS have no word: such a write is ignored and '
           'CE_TW is raised in simulation.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 23 fer_top
# ---------------------------------------------------------------------------
def fer_top_page():
    p = Page('23 fer_top', 'fer_top: FER loop top with AXI4-Lite register interface (instances and wiring only)',
             src2(['rtl/l3/fer_top.sv', 'docs/spec/fer_arch.md 10', 'hierarchy.md 6.4'],
                  'FCLK_MHZ 100, ADDR_W 12, G 10, DW 16, SFD 4, ENC_OFD 2, CE_OFD 16, P = Z = 128, W_CH 6. No logic of its own; reset only in the sub-modules.'))
    p.group(140, 80, 1500, 560, 'fer_top', align='left')
    ax = p.box(200, 220, 140, 120, 'u_axil<br><b>axil_slave</b><br>ADDR_W 12, DATA_W 32<br>(page 12)', 'bus')
    cs = p.box(600, 140, 240, 320, 'u_csr<br><b>fer_csr</b><br>register map, run control<br>(start / stop / done_sticky),<br>busy write rules, ERR,<br>'
               'LUT window, TAB window,<br>counter read-back with<br>LO / HI shadow pairs<br>(page 25)', 'bus')
    lp = p.box(1240, 140, 280, 320, 'u_loop<br><b>fer_loop</b><br>frames -&gt; IP3 -&gt; IP5 -&gt; IP2 -&gt; IP1<br>-&gt; compare -&gt; counters<br>(pages 24, 26 .. 28)', 'dp')
    p.port(ax, 's_axi_* (AXI4-Lite)<br>addr [12], data [32]', 'l', 0.5, 'data', length=140)
    p.edge(ax, cs, 'reg_we, reg_wa [12], reg_wd [32]<br>reg_re, reg_ra [12], reg_rd [32]', 'ctrl', s='r', t='l', sf=0.5, tf=0.4375, both=True)
    def row(f):
        return 140 + f * 320
    p.edge(cs, lp, 'start, stop', 'ctrl', s='r', t='l', sf=0.08, tf=0.08)
    p.edge(cs, lp, 'cfg: seed [64], f0 [64], nfr [32], max_fe [32],<br>zero, iter_max [6], et [2], npt [6], ob [2], sof [24]', 'ctrl',
           s='r', t='l', sf=0.22, tf=0.22)
    p.edge(cs, lp, 'lut [64*W_CH = 384]', 'data', s='r', t='l', sf=0.38, tf=0.38)
    p.edge(cs, lp, 'tw_en, tw_s [3], tw_j [6], tw_d [32]', 'ctrl', s='r', t='l', sf=0.52, tf=0.52)
    p.edge(lp, cs, 'busy, done', 'status', s='l', t='r', sf=0.68, tf=0.68)
    p.edge(lp, cs, 'c_fr, c_fe, c_fei, c_ud, c_ok [32], c_rg [32], c_itm [6],<br>c_be [48], c_it [40], cyc [48]', 'status',
           s='l', t='r', sf=0.84, tf=0.84)
    p.port(cs, 'irq_o = done_sticky', 'b', 0.5, 'status', out=True, length=80)
    p.port(lp, 'fr_* (fr_valid .. fr_cnt): not connected', 'b', 0.5, 'status', out=True, length=80)
    p.note(200, 660, 1300, 70,
           'The wiring is the whole module: the names on the arrows are the wires of fer_top (start, stop, busy, done, seed, f0, nfr, max_fe, zero, '
           'iter_max, et, npt, ob, sof, lut, tw_*, c_*). The frame result port fr_* of fer_loop is left open; testbenches read it through the '
           'hierarchy (u_loop). irq_o = done_sticky (level), cleared by a CTRL write while not busy.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 24 fer_loop
# ---------------------------------------------------------------------------
def fer_loop_page():
    p = Page('24 fer_loop', 'fer_loop: PL Monte Carlo FER loop (instances, wiring, loop control)',
             src2(['rtl/l3/fer_loop.sv', 'docs/spec/fer_arch.md 2, 2.4, 3, 4'],
                  'Default G 10, DW 16, SFD 4, ENC_OFD 2, CE_OFD 16, P = Z = 128, LPB 16, W_CH 6. Every stream between modules is valid / ready '
                  '(only the payload is labelled).'))
    p.group(140, 90, 1520, 710, 'fer_loop', align='left')
    X = [200 + 240 * i for i in range(6)]
    dg = p.box(X[0], 200, 140, 100, 'u_dg<br><b>dp_gen</b> (data)<br>K 8192, DW 16<br>(page 26)', 'dp')
    en = p.box(X[1], 200, 140, 100, 'u_enc<br><b>ldpc_enc_core</b><br>OFD 2', 'dp')
    ce = p.box(X[2], 200, 140, 100, 'u_ce<br><b>chan_emu_core</b><br>G 10, OFD 16<br>(page 19)', 'dp')
    lg = p.box(X[3], 200, 140, 100, 'u_lg<br><b>llr_gen</b><br>fmt_i = 2, LPB 16', 'dp')
    ld = p.box(X[4], 200, 140, 100, 'u_ld<br><b>llr_load</b><br>P 128, LPB 16', 'dp')
    dc = p.box(X[5], 200, 140, 100, 'u_dec<br><b>ldpc_dec_core</b><br>run_i = busy_q', 'dp')
    sf = p.box(X[1], 420, 140, 80, 'u_sf<br><b>sync_fifo</b><br>W 128, DEPTH SFD 4', 'mem')
    rg = p.box(X[3], 420, 140, 90, 'u_rg<br><b>dp_gen</b> (ref)<br>abort_i = fin_end', 'dp')
    cm = p.box(X[4], 420, 140, 90, 'u_cmp<br><b>fer_cmp</b><br>K 8192<br>(page 28)', 'dp')
    op = p.box(X[5], 420, 140, 90, 'u_op<br><b>out_pack</b><br>out_en = stat_en =<br>out_info = 1', 'dp')
    ct = p.box(400, 630, 600, 90, 'loop control (reset)<br>busy_q, done_q, stop_q, nem_q [32] (frames to IP5), ncp_q [32] (frame results),<br>'
               'nrg_q [32] (llr_load range_ev_o), cyc_q [48]<br>start = start_i &amp;&amp; !busy_q; fin_end = busy_q &amp;&amp; dg_fin &amp;&amp; ncp_q = nem_q &amp;&amp; !fr_v', 'ctrl')
    # forward path
    p.edge(dg, en, 'm_data [64]', 'data')
    p.edge(en, ce, 'e_data [64]', 'data')
    p.edge(ce, lg, 'c_data [64]', 'data')
    p.edge(lg, ld, 'lg_data<br>[LPB*8 = 128]', 'data')
    p.edge(ld, dc, 'llr_wdata [768],<br>llr_waddr, llr_we', 'data', sf=0.15, tf=0.15, ldy=26)
    p.edge(ld, dc, 'll_rdy', 'ctrl', sf=0.5, tf=0.5)
    p.edge(dc, ld, 'llr_rel', 'ctrl', s='l', t='r', sf=0.85, tf=0.85)
    # state path
    p.edge(dg, sf, 's_data [128]', 'data', s='b', t='l', sf=0.8, lpos=-0.2)
    p.edge(sf, ce, 'sf_data [128]', 'data', s='r', t='b', pts=[(X[2] + 70, 460)], lpos=-0.6)
    # decoder output
    p.edge(dc, op, 'hd_rdata [P = 128], un_sh', 'data', s='b', t='t', sf=0.12, tf=0.12, ldy=-82, lpos=0.6)
    p.edge(op, dc, 'hd_re, hd_raddr [HAW],<br>hd_free, un_a', 'ctrl', s='t', t='b', sf=0.5, tf=0.5, ldy=70, lpos=0.3)
    p.edge(dc, op, 'cw_done, st_iters, st_ok,<br>st_nunsat, st_hchg, st_half', 'status', s='b', t='t', sf=0.88, tf=0.88, ldy=62)
    p.edge(op, cm, 'wd_data [64]', 'data', sf=0.3, tf=0.3, s='l', t='r')
    p.edge(cm, op, 'wr_done, wd_ready', 'ctrl', s='r', t='l', sf=0.75, tf=0.75)
    p.edge(rg, cm, 'r_data [64]', 'data')
    # control
    p.edge(ct, dg, 'start, stop_i = stop_q || hit', 'ctrl', s='l', t='b', sf=0.33, tf=0.15, pts=[(221, 660)], lpos=0.5)
    p.edge(dg, ct, 'dg_fin, s_hs', 'status', s='b', t='l', sf=0.5, tf=0.8, pts=[(270, 700)], lpos=0.0)
    p.edge(ct, rg, 'start, abort_i = fin_end', 'ctrl', s='t', t='b', sf=0.94, tf=0.5, lpos=-0.5)
    p.edge(cm, ct, 'fr_v, hit', 'status', s='b', t='r', sf=0.3, tf=0.5, lpos=-0.4)
    # ports
    p.port(dg, 'cfg_seed_i [64], cfg_f0_i [64],<br>cfg_nfr_i [32], cfg_zero_i', 't', 0.5, 'ctrl', length=110)
    p.port(rg, 'cfg_seed_i, cfg_f0_i,<br>cfg_nfr_i, cfg_zero_i', 'l', 0.8, 'ctrl', length=150)
    p.port(ce, 'cfg_npt_i [6], cfg_ob_i [2], cfg_sof_i [24],<br>tw_* (tw_en_i &amp;&amp; !busy_q)', 't', 0.5, 'ctrl', length=110)
    p.port(lg, 'lut_i [64*W_CH = 384]', 't', 0.5, 'data', length=110)
    p.port(dc, 'cfg_iter_max_i [6],<br>cfg_et_i [2]', 't', 0.5, 'ctrl', length=110)
    p.port(cm, 'cnt_* (frames .. itmax_ok), fr_*', 'b', 0.8, 'status', out=True, length=170)
    p.port(ct, 'start_i, stop_i', 'b', 0.25, 'ctrl', length=60)
    p.port(ct, 'busy_o, done_o, cyc_o [48],<br>cnt_range_o [32]', 'b', 0.75, 'status', out=True, length=60)
    p.note(200, 820, 1400, 70,
           'Frame f = (seed, stream f0 + f). u_dg sends the state after the message to u_sf BEFORE the message beats (deadlock otherwise, '
           'fer_arch.md 2.2); u_ce takes it when it starts the frame. u_rg regenerates the same messages for u_cmp (no codeword is stored). '
           'u_op commands are accepted at once (cmd_ready_i = 1). end: busy_q = 0 and done_o 1 cycle after the last frame result. '
           'u_ld range_ev_o is counted in nrg_q; u_ce idle_o is only checked in simulation (FL_END).')
    p.legend(1780, 90)
    return p


# ---------------------------------------------------------------------------
# 25 fer_csr
# ---------------------------------------------------------------------------
def fer_csr_page():
    p = Page('25 fer_csr', 'fer_csr: register file and run control of the FER loop (internal)',
             src2(['rtl/l3/fer_csr.sv', 'docs/spec/fer_arch.md 10.1, 10.2'],
                  'ADDR_W 12, FCLK_MHZ 100, G 10, W_CH 6. Strobes from axil_slave; one write and one read per cycle, a read in the write cycle '
                  'returns the state before the write. Run control states: docs/diagrams/fer_csr_run.md.'))
    p.group(140, 80, 1500, 680, 'fer_csr', align='left')
    dec = p.box(200, 150, 230, 110, 'address decode<br>wr_hit / rd_hit: addr[31:8] = 0<br>lut_wr / lut_rd: addr[31:8] = 1<br>'
                'tab_wr: addr[31:11] = 1<br>&amp;&amp; addr[7:2] != 63; wr_w / rd_w = addr[7:2]', 'bus')
    cfg = p.box(540, 150, 280, 130, 'configuration registers<br>(written only while !busy_i)<br>seed, f0 [32 + 32 each], nfr, mfe [32],<br>'
                'itmax_r [32] (reset 20), flags_r [3] (reset 1),<br>npt_r [6], ob_r [2], sof_r [24]', 'bus')
    lut = p.box(920, 150, 240, 110, 'lut_q [64] x [W_CH = 6]<br>write: int8 saturated to W_CH<br>(while !busy_i), out of range:<br>LLR_RANGE; read sign-extended', 'mem')
    tw = p.box(1240, 150, 250, 110, 'channel table write port<br>tw_en_o = tab_wr &amp;&amp; !busy_i<br>tw_s_o = addr[10:8], tw_j_o = addr[7:2]<br>'
               'tw_d_o = wr_data_i [32]', 'dp')
    rc = p.box(200, 360, 320, 150, 'run control (comb.)<br>ctrl_wr = wr_hit &amp;&amp; wr_w = CTRL<br>start_req = ctrl_wr &amp;&amp; wr_data_i[0]<br>'
               'cfg_ok = itmax_r in 1..63 &amp;&amp; et != 3<br>start_o = start_req &amp;&amp; !busy_i &amp;&amp; cfg_ok<br>stop_o = ctrl_wr &amp;&amp; wr_data_i[1] &amp;&amp; busy_i', 'ctrl')
    st = p.box(620, 360, 260, 110, 'state (reset)<br>done_q (done_sticky): set by done_i,<br>cleared by ctrl_wr &amp;&amp; !busy_i (wins)<br>'
               'runs_q [32] += done_i', 'ctrl')
    er = p.box(940, 360, 260, 130, 'err_q [6] (W1C, set wins)<br>START_BUSY, BAD_CFG, CFG_BUSY,<br>TAB_BUSY, LUT_BUSY, LLR_RANGE<br>'
               'set by writes while busy_i, bad start,<br>out-of-range LUT write', 'ctrl')
    sh = p.box(1260, 360, 220, 100, 'shadows<br>beh_q [16], ith_q [8], cyh_q [16]<br>latched by the X_LO read', 'dp')
    rm = p.box(540, 590, 700, 100, 'read mux (comb., state before the write of the same cycle)<br>constants ID 0x4645_0001, CONFIG, CODE_ID, CODE_HASH; '
               'STATUS = {err_any, done_q, busy_i || done_i};<br>configuration registers, counters, shadows; LUT window read; else 0', 'bus')
    p.port(dec, 'wr_en_i, wr_addr_i [12],<br>wr_data_i [32]', 'l', 0.5, 'ctrl', length=130)
    p.port(rm, 'rd_en_i, rd_addr_i [12]', 'l', 0.3, 'ctrl', length=300)
    p.port(rm, 'rd_data_o [32]', 'l', 0.75, 'data', out=True, length=300)
    p.port(rc, 'busy_i', 'l', 0.8, 'status', length=130)
    p.port(rc, 'start_o, stop_o', 'b', 0.15, 'ctrl', out=True, length=50)
    p.port(st, 'done_i', 'r', 0.5, 'status', length=60)
    p.port(st, 'done_sticky_o', 'b', 0.12, 'status', out=True, length=50)
    p.port(cfg, 'cfg_seed_o [64], cfg_f0_o [64], cfg_nfr_o, cfg_max_fe_o [32],<br>cfg_zero_o, cfg_iter_max_o [6], cfg_et_o [2], cfg_npt_o [6],<br>cfg_ob_o [2], cfg_sof_o [24]',
           't', 0.5, 'ctrl', out=True, length=70)
    p.port(lut, 'lut_o [64*W_CH = 384]', 't', 0.5, 'data', out=True, length=70)
    p.port(tw, 'tw_en_o, tw_s_o [3], tw_j_o [6], tw_d_o [32]', 't', 0.5, 'ctrl', out=True, length=70)
    p.port(sh, 'cnt_be_i [48], cnt_iters_i [40],<br>cyc_i [48]', 'r', 0.5, 'status', length=170)
    p.port(rm, 'cnt_frames_i .. cnt_range_i [32] (counters of fer_loop)', 'b', 0.5, 'status', length=40)
    p.edge(dec, cfg, 'cfg_wr, wr_w, wr_data', 'ctrl')
    p.edge(dec, lut, 'lut_wr, wr_w, wr_data', 'ctrl', s='b', t='b', sf=0.8, tf=0.5, pts=[(384, 300), (1040, 300)], lpos=0.3)
    p.edge(dec, tw, 'tab_wr, wr_a32', 'ctrl', s='b', t='b', sf=0.6, tf=0.5, pts=[(338, 315), (1365, 315)], lpos=0.7)
    p.edge(dec, rc, 'ctrl_wr, wr_data_i[1:0]', 'ctrl', s='b', t='t', sf=0.12, tf=0.09)
    p.edge(cfg, rc, 'itmax_r, flags_r<br>(cfg_ok)', 'status', s='b', t='t', sf=0.05, tf=0.95, pts=[(554, 335), (504, 335)], lpos=0.5)
    p.edge(rc, st, 'ctrl_wr<br>&amp;&amp; !busy_i', 'ctrl')
    p.edge(rc, er, 'START_BUSY, BAD_CFG', 'ctrl', s='b', t='b', sf=0.8, tf=0.25, pts=[(456, 540), (1005, 540)], lpos=0.85)
    p.edge(st, rm, 'done_q, runs_q', 'status', s='b', t='t', sf=0.5, tf=0.3)
    p.edge(er, rm, 'err_q', 'status', s='b', t='t', sf=0.8, tf=0.87)
    p.edge(sh, rm, 'shadows', 'status', s='b', t='r', sf=0.5, tf=0.5, pts=[(1370, 640)], lpos=0.3)
    p.note(200, 780, 1340, 50,
           'While busy_i: configuration, LUT and TAB writes are ignored and set CFG_BUSY / LUT_BUSY / TAB_BUSY (fer_arch.md 10.2); '
           'a start while busy sets START_BUSY; an idle stop is ignored (no error). Simulation check FC_DONE (done_i while busy_i).')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 26 dp_gen
# ---------------------------------------------------------------------------
def dp_gen_page():
    p = Page('26 dp_gen', 'dp_gen: FER loop data PRNG, frame state and message stream (internal)',
             src2(['rtl/l1/dp_gen.sv', 'docs/spec/fer_arch.md 2.2'],
                  'K 8192 -&gt; KB = K / 64 = 128 beats per message, BCW = 7; DW 16 -&gt; sm_seed LATENCY 21. Three stages: seed -&gt; A (state) -&gt; B (message).'))
    p.group(140, 80, 1500, 480, 'dp_gen', align='left')
    cf = p.box(200, 150, 300, 100, 'run config (enable at start_i)<br>seed_q [64], sm_q [64] (stream: f0_i, +1 per seed),<br>nfr_q [32], zero_q', 'dp')
    sc = p.box(200, 340, 300, 140, 'seed stage control (reset)<br>run_q, sr_q, fc_q [32] (frames started)<br>more = run_q &amp;&amp; !stop_i &amp;&amp; fc_q != nfr_q<br>'
               'sd_go = more &amp;&amp; !sd_busy &amp;&amp; !sd_done<br>&amp;&amp; (!sr_q || take) &amp;&amp; !start_i &amp;&amp; !abort_i', 'ctrl')
    us = p.box(580, 150, 200, 100, 'u_seed <b>sm_seed</b><br>DW 16, LATENCY 21<br>st_o [128]<br>(page 27)', 'dp')
    af = p.box(880, 150, 230, 110, 'stage A: as_q (reset), ac_q [7]<br>A_IDLE -(take)-&gt; A_SKIP (KB cycles,<br>none if zero) -&gt; A_ST (s_valid_o)<br>-&gt; A_RDY -(hand)-&gt; A_IDLE', 'ctrl')
    ad = p.box(880, 340, 230, 110, 'xa_q [128], sa_q [128]<br>take: xa_q, sa_q &lt;- st_o<br>A_SKIP: xa_q &lt;- step(step(xa_q))', 'dp')
    bf = p.box(1230, 150, 230, 110, 'stage B: bm_q, bc_q [7] (reset)<br>hand = A_RDY &amp;&amp; !bm_q: bm_q &lt;- 1<br>KB beats (m_hs), then idle', 'ctrl')
    bd = p.box(1230, 340, 230, 130, 'xb_q [128]<br>hand: xb_q &lt;- sa_q<br>m_data_o = zero_q ? 0 :<br>{scr(xb1[63:32]), scr(xb_q[63:32])}<br>xb1 = step(xb_q); m_hs: xb_q &lt;- step(xb1)', 'dp')
    p.port(cf, 'start_i, seed_i [64],<br>f0_i [64], nfr_i [32],<br>zero_i', 'l', 0.5, 'data', length=150)
    p.port(sc, 'stop_i, abort_i', 'l', 0.5, 'ctrl', length=150)
    p.port(sc, 'fin_o, busy_o = !fin_o', 'b', 0.5, 'status', out=True, length=60)
    p.port(af, 's_ready_i', 't', 0.25, 'ctrl', length=60)
    p.port(af, 's_valid_o', 't', 0.75, 'ctrl', out=True, length=60)
    p.port(ad, 's_data_o [128] = xa_q', 'b', 0.5, 'data', out=True, length=60)
    p.port(bf, 'm_ready_i', 't', 0.25, 'ctrl', length=60)
    p.port(bf, 'm_valid_o', 't', 0.75, 'ctrl', out=True, length=60)
    p.port(bd, 'm_data_o [64]', 'b', 0.5, 'data', out=True, length=60)
    p.edge(cf, us, 'seed_q, sm_q [64]', 'data')
    p.edge(sc, cf, 'sd_go: sm_q += 1', 'ctrl', s='t', t='b')
    p.edge(sc, us, 'sd_go', 'ctrl', s='r', t='b', sf=0.8, tf=0.7, pts=[(720, 452)], lpos=0.5)
    p.edge(us, sc, 'sd_busy, sd_done', 'status', s='b', t='r', sf=0.3, tf=0.3, pts=[(640, 382)], lpos=0.0)
    p.edge(us, ad, 'st_o [128]', 'data', s='r', t='l', pts=[(830, 200), (830, 395)], lpos=0.5)
    p.edge(af, ad, 'take, A_SKIP', 'ctrl', s='b', t='t')
    p.edge(ad, bd, 'sa_q [128]', 'data')
    p.edge(af, bf, 'A_RDY, hand', 'ctrl', both=True)
    p.edge(bf, bd, 'hand, m_hs', 'ctrl', s='b', t='t')
    p.note(200, 580, 1260, 110,
           'Frame f: seed (sm_seed, stream f0 + f) -&gt; A: skip pass of KB cycles advances xa_q past the message words (2 steps per cycle) and '
           'sends the state of the first channel cell on s_*; sa_q keeps the seeded state for B -&gt; B: KB beats, beat b = {word 2b+1, word 2b}, '
           'word = rotl(s[1] * 5, 7) * 9. The state leaves before the first beat of the frame (A runs at most one frame ahead of B). '
           'Frame spacing max(LATENCY_seed + 1, KB + 3) = 131 for m128 [calc = measured, fer_arch.md 2.2, 7]. start_i / abort_i drop everything in progress.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 27 sm_seed
# ---------------------------------------------------------------------------
def sm_seed_page():
    p = Page('27 sm_seed', 'sm_seed: digit-serial rng_seed (splitmix64 seeding of xoshiro128**), internal',
             src2(['rtl/l0/sm_seed.sv', 'docs/spec/fer_arch.md 2.1'],
                  'DW 16: ND = 64 / DW = 4 cycles per 64-bit multiply, five multiplies (phases ph 0 .. 4), LATENCY = 5 ND + 1 = 21. All products mod 2^64.'))
    p.group(140, 80, 1500, 600, 'sm_seed', align='left')
    ct = p.box(200, 140, 330, 100, 'control (reset)<br>run_q, done_q, ph_q [3], k_q [KW = 2]<br>last = (k_q = ND - 1)', 'ctrl')
    op = p.box(200, 330, 190, 70, 'op_q [64]<br>multiplicand, &gt;&gt; DW per digit', 'dp')
    cs = p.box(200, 440, 190, 70, 'cs_q [64]<br>constant C0 / C1 / C2,<br>&lt;&lt; DW per digit', 'dp')
    ml = p.box(480, 380, 210, 90, 'acc_n = acc_q +<br>op_q[DW-1:0] * cs_q<br>(DW 16 x 64 bit)', 'dp')
    ac = p.box(770, 380, 140, 90, 'acc_q [64]<br>(cleared at last digit)', 'dp')
    ph = p.box(990, 300, 430, 210, 'at the last digit (by ph_q):<br>ph0: x1 = (x_q ^ acc_n) + GOLD; op &lt;- x1 ^ x1&gt;&gt;30; cs &lt;- C1<br>'
               'ph1: op &lt;- acc_n ^ acc_n&gt;&gt;27; cs &lt;- C2<br>ph2: a_n = acc_n ^ acc_n&gt;&gt;31 (a_q); x2 = x_q + GOLD;<br>op &lt;- x2 ^ x2&gt;&gt;30; cs &lt;- C1<br>'
               'ph3: as ph1<br>ph4: st_q &lt;- {a_n, a_q}; done_q', 'dp')
    rg = p.box(990, 570, 430, 70, 'x_q [64] (seed, then x1 / x2), a_q [64], st_q [128]<br>(st_q holds from done_o to the next start_i)', 'dp')
    p.port(ct, 'start_i, abort_i', 'l', 0.5, 'ctrl', length=150)
    p.port(op, 'stream_i [64] (loaded at start_i)', 'l', 0.5, 'data', length=150)
    p.port(rg, 'seed_i [64] (-&gt; x_q at start_i)', 'l', 0.3, 'data', length=850)
    p.port(ct, 'busy_o, done_o', 'r', 0.5, 'status', out=True, length=100)
    p.port(rg, 'st_o [128]', 'r', 0.5, 'data', out=True, length=100)
    p.edge(op, ml, 'op_q[DW-1:0]', 'data', s='r', t='l', sf=0.5, tf=0.25)
    p.edge(cs, ml, 'cs_q', 'data', s='r', t='l', sf=0.5, tf=0.8)
    p.edge(ml, ac, 'acc_n', 'data')
    p.edge(ac, ml, 'acc_q', 'data', s='t', t='t', sf=0.5, tf=0.8, pts=[(840, 350), (649, 350)], lpos=0.0)
    p.edge(ml, ph, 'acc_n', 'data', s='b', t='b', sf=0.5, tf=0.1, pts=[(585, 530), (1033, 530)], lpos=-0.2)
    p.edge(ct, ph, 'ph_q, last', 'ctrl', s='r', t='t', sf=0.3, tf=0.5, pts=[(1205, 170)])
    p.edge(ph, rg, 'x_q, a_q, st_q', 'data', s='b', t='t', sf=0.5, tf=0.5)
    p.note(200, 700, 1240, 70,
           'Constants (from the RTL): C0 = 64\'hD1B54A32D192ED03 (stream multiplier), C1 = 64\'hBF58476D1CE4E5B9, C2 = 64\'h94D049BB133111EB, '
           'GOLD = 64\'h9E3779B97F4A7C15. State {s[3], s[2], s[1], s[0]} = {b[63:32], b[31:0], a[63:32], a[31:0]}. The all-zero-state branch of rng_seed is '
           'not implemented (unreachable, fer_arch.md 2.1). Results of ph0 / ph2 also reload op_q and cs_q for the next multiply (text in the right box).')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 28 fer_cmp
# ---------------------------------------------------------------------------
def fer_cmp_page():
    p = Page('28 fer_cmp', 'fer_cmp: information-bit compare, frame result and counters (internal)',
             src2(['rtl/l1/fer_cmp.sv', 'docs/spec/fer_arch.md 2.3, 3'],
                  'K 8192 -&gt; KB = 128 information beats per frame, BCW = 8, NEW = 14. h stream per frame: KB information beats, then one status beat.'))
    p.group(140, 80, 1500, 640, 'fer_cmp', align='left')
    ct = p.box(200, 140, 340, 110, 'beat position (reset)<br>bc_q [8]: 0 .. KB-1 information, KB status<br>info = bc_q &lt; KB<br>'
               'h_ready_o = info ? r_valid_i : 1<br>r_ready_o = info &amp;&amp; h_valid_i', 'ctrl')
    wd = p.box(640, 170, 230, 70, 'wr_done: wd_q =<br>(hs_i &amp;&amp; bc_q = KB-1) || hs_s', 'ctrl')
    xr = p.box(200, 330, 170, 70, 'h_data_i ^ r_data_i [64]<br>(join: hs_i)', 'dp')
    pc = p.box(480, 330, 160, 70, 'u_pc <b>popcnt</b><br>N 64, PIPE 1<br>cnt_o [7]', 'dp')
    ne = p.box(720, 330, 190, 80, 'nei_q [NEW = 14]<br>nei_f = nei_q + pc_c<br>(cleared by the status beat)', 'dp')
    rc = p.box(960, 310, 260, 130, 'frame record (enable hs_s)<br>fidx_q [32], fnei_q [14], fok_q = h[6],<br>fit_q [6] = h[5:0], fns_q [11] = h[26:16]<br>'
               'ffe_q = (h[26:16] != 0) || (nei_f != 0)<br>fcnt_q = !frz_q', 'dp')
    cn = p.box(960, 520, 330, 130, 'counters (reset, clr_i), cycle after fr_valid_o if fcnt_q<br>c_fr, c_fe, c_fei, c_ud, c_ok [32],<br>c_be [48], c_it [40], itm_q [6]<br>'
               'fe += ffe_q; fei += (fnei_q != 0); ud += ok &amp;&amp; ffe_q', 'ctrl')
    fz = p.box(1380, 520, 230, 130, 'stop rule (reset)<br>frz_q: fr_n = nfr_q ||<br>(mfe_q != 0 &amp;&amp; fe_n &gt;= mfe_q)<br>hit_q: mfe_q != 0 &amp;&amp; fe_n &gt;= mfe_q<br>nfr_q, mfe_q: clr_i', 'ctrl')
    p.port(ct, 'h_valid_i, r_valid_i', 'l', 0.3, 'ctrl', length=130)
    p.port(ct, 'h_ready_o, r_ready_o', 'l', 0.75, 'ctrl', out=True, length=130)
    p.port(xr, 'h_data_i [64]', 'l', 0.3, 'data', length=130)
    p.port(xr, 'r_data_i [64]', 'l', 0.75, 'data', length=130)
    p.port(wd, 'wr_done_o', 'r', 0.5, 'ctrl', out=True, length=100)
    p.port(rc, 'fr_valid_o, fr_idx_o [32], fr_nei_o [14], fr_ok_o,<br>fr_iters_o [6], fr_nunsat_o [11], fr_fe_o, fr_cnt_o', 'r', 0.3, 'status', out=True, length=380)
    p.port(cn, 'cnt_frames_o .. cnt_itmax_ok_o', 'b', 0.5, 'status', out=True, length=50)
    p.port(fz, 'hit_o, frz_o', 'b', 0.5, 'status', out=True, length=50)
    p.port(fz, 'clr_i, nfr_i [32], max_fe_i [32]', 't', 0.5, 'ctrl', length=100)
    p.edge(ct, xr, 'hs_i', 'ctrl', s='b', t='t', sf=0.25, tf=0.5)
    p.edge(ct, wd, 'hs_i, hs_s', 'ctrl')
    p.edge(xr, pc, 'x_i [64],<br>valid_i', 'data')
    p.edge(pc, ne, 'cnt_o [7],<br>valid_o', 'data')
    p.edge(ne, rc, 'nei_f [14]', 'data')
    p.edge(ct, rc, 'hs_s (status beat)', 'ctrl', s='r', t='t', sf=0.05, tf=0.5, pts=[(1090, 146)], lpos=0.3)
    p.edge(rc, cn, 'fv_q, ffe_q, fok_q, fit_q, fnei_q', 'data', s='b', t='t', sf=0.5, tf=0.5, lpos=0.0)
    p.edge(cn, fz, 'fr_n, fe_n', 'ctrl', s='r', t='l')
    p.note(200, 560, 700, 120,
           'Information beats are taken from h and r together (join); XOR -&gt; popcount -&gt; nei. The status beat is taken from h alone: '
           'the frame result {nei, ok, iters, nunsat} forms in that cycle and is on fr_* in the next (fr_valid_o 1 cycle). '
           'fe_f = (nunsat != 0) || (nei != 0) is the codeword-error rule of fer_arch.md 3. After frz_q the frames pass with fr_cnt_o = 0 and the '
           'counters stay.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 29 system (build F)
# ---------------------------------------------------------------------------
def system_f():
    p = Page('29 system (build F)', 'nand-ecc-subsystem build F: FER loop top fer_top on the Zybo Z7-20 PS7 '
             '(script basis, board unverified)',
             src2(['rtl/l3/fer_top.sv', 'fpga/sys/src/fer_bd.v', 'fpga/sys/create_project.tcl', 'docs/spec/system.md 1.2, 1.3',
                   'fer_arch.md 10'],
                  'PS7 side from the Tcl script (BUILD=F), never built in Vivado (UNVERIFIED). Board parameters: FCLK_MHZ 100, '
                  'G 10, P = Z = 128 (code m128); the other fer_top parameters keep their defaults (ADDR_W 12, DW 16, SFD 4, '
                  'ENC_OFD 2, CE_OFD 16).'))
    arm = p.box(20, 100, 200, 140, 'ARM Cortex-A9 (PS7)<br>bare-metal C (fpga/sys/sw):<br>sys_f.c, drv.c, hal_xil.c,<br>'
                'table load, run control,<br>ARM replay (golden frame loop)<br>compares the 8 counters', 'ext')
    p.group(250, 80, 180, 420, 'PS7 ports (script)')
    gp0 = p.box(270, 150, 140, 60, 'M_AXI_GP0<br>AXI4-Lite master', 'ext')
    irqp = p.box(270, 260, 140, 60, 'IRQ_F2P[0]<br>GIC ID 61', 'ext')
    p.box(270, 350, 140, 60, 'S_AXI_HP0..3:<br>not used', 'ext', fs=10)
    p.box(270, 425, 140, 60, 'FCLK_CLK0 100 MHz<br>FCLK_RESET0_N<br>(-&gt; rst_ps7)', 'ext', fs=10)

    p.group(470, 80, 220, 420, 'PL interconnect (script)')
    icc = p.box(490, 130, 180, 100, '<b>ic_ctrl</b> 1 -&gt; 1<br>slot 0: fer_0 0x43C0_0000<br>64 KiB', 'bus', fs=10)
    p.box(490, 425, 180, 60, 'rst_ps7 (proc_sys_reset)<br>peripheral_aresetn -&gt; rst_n', 'bus', fs=10)
    p.box(490, 350, 180, 60, 'no irq_cat: one irq_o<br>-&gt; IRQ_F2P directly', 'bus', fs=10)

    g = p.group(800, 80, 1250, 420, 'fer_0 (shell fer_bd: aclk, aresetn, s_axi [addr 16], irq; S_ADDR_W 16, FCLK_MHZ 100, G 10, P 128)', align='left')
    t = p.group(840, 130, 1170, 330, 'u_top <b>fer_top</b> (page 23): FCLK_MHZ 100, ADDR_W 12, G 10, P = Z = 128; shell passes s_axi addr [11:0]', align='left')
    ax = p.box(880, 220, 170, 110, 'u_axil <b>axil_slave</b><br>ADDR_W 12, DATA_W 32<br>(page 12)', 'bus')
    cs = p.box(1240, 190, 230, 170, 'u_csr <b>fer_csr</b><br>CTRL start / stop, STATUS,<br>ERR, LUT, TAB, counters<br>(page 25)', 'bus')
    lp = p.box(1700, 190, 270, 170, 'u_loop <b>fer_loop</b><br>dp_gen, IP3 core, chan_emu (IP5),<br>llr_gen, IP1 core, out_pack,<br>fer_cmp<br>'
               '(pages 24, 26 .. 28)<br>no AXI master, no DDR', 'dp')
    p.edge(ax, cs, 'reg_we/re, reg_wa/ra [12],<br>reg_wd/rd [32]', 'ctrl', s='r', t='l', both=True, tf=0.5, sf=0.5)
    p.edge(cs, lp, 'start, stop, cfg, lut [384],<br>tw_* (table)', 'ctrl', s='r', t='l', sf=0.3, tf=0.3)
    p.edge(lp, cs, 'busy, done, c_* counters', 'status', s='l', t='r', sf=0.75, tf=0.75)

    p.edge(arm, gp0, 'register<br>access', 'ctrl', s='r', t='l', sf=0.18, tf=0.25, pts=[(245, 125), (245, 165)], lpos=0.0)
    p.edge(irqp, arm, 'irq', 'status', s='l', t='r', tf=0.9, pts=[(235, 290), (235, 226)], lpos=0.0)
    p.edge(gp0, icc, 'GP0', 'ctrl', s='r', t='l', sf=0.5, tf=0.5, both=True)
    p.edge(icc, g, 's_axi_*<br>addr [16 -&gt; 12], data [32]', 'ctrl', s='r', t='l', sf=0.5, tf=(180 - 80) / 420.0, both=True, lpos=0.0)
    p.edge(g, irqp, 'irq_o = done_sticky (level)', 'status', s='l', t='r', sf=0.5, tf=0.5, lpos=0.0)

    p.note(20, 530, 410, 150,
           'Flow of an FER run (fer_arch.md 10.3, system.md 5.3): the ARM loads the channel table (TAB, CH_CFG, SOF, LUT), '
           'writes SEED / F0 / NFR / MAX_FE / ITER_MAX / FLAGS, starts the loop (CTRL = 1) and waits on STATUS or the irq level; '
           'the loop makes frames, encodes, applies the channel, decodes and compares on its own; the ARM reads the counters '
           '(LO before HI) and compares them with its own replay of the same frames.')
    p.note(450, 560, 1580, 120,
           'UNVERIFIED (not built in Vivado, board not run): PS7 block, interconnect, interrupt wiring and address from '
           'fpga/sys/create_project.tcl (BUILD=F) and fpga/sys/src/fer_bd.v. The whole FER loop is 62 .. 85 % of the XC7Z020 [estimate, '
           'no synthesis], so it is a bitstream of its own (build A is page 1). No HP port: nothing in fer_top reads or writes DDR. '
           'Fallback if it does not fit: G 5 or P 64 (fer_arch.md 8; P 64 has no fer_top-level simulation evidence).')
    p.legend(2080, 90)
    return p


PAGES = [system, dec_top, dec_csr, dec_core, dec_ctrl, cnu, vnu, etu, lgen, lload, opack, axil, engines, enc_top,
         enc_csr, enc_core, enc_acc, leaves,
         ce_core, xo_page, ce_lane_page, ce_tmem_page,
         fer_top_page, fer_loop_page, fer_csr_page, dp_gen_page, sm_seed_page, fer_cmp_page, system_f]


if __name__ == '__main__':
    write(sys.argv[1], [f() for f in PAGES])
