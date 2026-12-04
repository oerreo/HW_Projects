#!/usr/bin/env python3
"""pqc-ntt-ip architecture diagram spec (hw-arch-drawio).

  python3 arch.py <out.drawio>        (from docs/diagrams/gen: python3 arch.py ../architecture.drawio)

Pages (top first, then the hierarchy from top to bottom, one page per module
with an internal process; pure wrappers are on page 1 only):
   1 top               Zybo Z7-20 block design + pqc_ntt_axi_top (u_axil, u_csr, u_core)
   2 axil_slave        AXI4-Lite channels -> register access strobes
   3 pqc_ntt_csr       register map, start/stream handshakes, done_sticky, ERR, CYCLES
   4 ntt_core          ntt_ctrl, 2 x coef_ram, zeta_rom, bfu and the datapath glue
   5 ntt_ctrl          FSM, counters, address generation, issue stage, delay lines
   6 memory            coef_ram (bank) and zeta_rom internals
   7 bfu               unified CT / GS butterfly pipeline
   8 mod_mul + L0      mod_mul, mod_red dispatch, mod_add / mod_sub / mod_half
   9 mod_red_barrett
  10 mod_red_mont12
  11 mod_red_shiftadd
  12 mod_red_k2red

Every name, width and latency is taken from the RTL headers and code listed in
each page's source line (commit below). The pipeline (cycle) view is
pipeline.drawio (gen/pipe.py).
"""
import html
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', '..', '..', '..', '..', '.claude', 'skills', 'hw-arch-drawio', 'scripts'))
from drawio_arch import LINE, Page, write  # noqa: E402

COMMIT = '0ac9403'
LEG_X = 1700


def free_edge(p, box, side, frac, pts, end, label, kind='data', out=True):
    """Port arrow with waypoints (Page.port() draws straight ports only).
    pts are listed from the box outward. out=True: arrow from the box (side, frac) through pts to the
    free point end. out=False: arrow from the free point end back through pts into the box."""
    fx, fy = {'l': (0.0, frac), 'r': (1.0, frac), 't': (frac, 0.0), 'b': (frac, 1.0)}[side]
    style = ('edgeStyle=orthogonalEdgeStyle;rounded=0;html=1;endArrow=block;endFill=1;%sfontSize=10;'
             'labelBackgroundColor=default;' % LINE[kind])
    wp = '<Array as="points">%s</Array>' % ''.join(
        '<mxPoint x="%d" y="%d"/>' % q for q in (pts if out else list(reversed(pts))))
    if out:
        style += 'exitX=%.3f;exitY=%.3f;exitDx=0;exitDy=0;' % (fx, fy)
        geo = '<mxPoint x="%d" y="%d" as="targetPoint"/>' % end
        ends = 'source="%s"' % box
    else:
        style += 'entryX=%.3f;entryY=%.3f;entryDx=0;entryDy=0;' % (fx, fy)
        geo = '<mxPoint x="%d" y="%d" as="sourcePoint"/>' % end
        ends = 'target="%s"' % box
    p.cells.append('<mxCell id="%s" value="%s" style="%s" edge="1" parent="1" %s>'
                   '<mxGeometry y="-9" relative="1" as="geometry">%s%s</mxGeometry></mxCell>'
                   % (p.nid(), html.escape(label), style, ends, geo, wp))


def src(files, extra=''):
    return 'Source: %s @ %s.%s' % (', '.join(files), COMMIT, (' ' + extra) if extra else '')


# ---------------------------------------------------------------------------
# 1 top
# ---------------------------------------------------------------------------
def top():
    p = Page('1 top', 'pqc_ntt_axi_top on Zybo Z7-20 (XC7Z020): system architecture',
             src(['rtl/l4/pqc_ntt_axi_top.sv', 'fpga/vivado/create_project.tcl', 'fpga/vivado/src/pqc_ntt_axi_bd.v'],
                 'Defaults: ALGO = 0 (BARRETT), PRE_REG = MUL_REG = RED_PIPE = OUT_REG = 0, ROM_OUT_REG = 1, '
                 'C_S_AXI_ADDR_WIDTH = 12, INTC = smartconnect. Single clock domain FCLK_CLK0.'))
    ddr = p.box(50, 90, 140, 60, 'DDR<br>(PS memory)', 'mem')
    host = p.box(240, 90, 120, 60, 'host PC<br>terminal', 'ext')
    p.group(20, 210, 370, 430, 'ps7 (processing_system7)')
    arm = p.box(50, 260, 140, 70, 'ARM Cortex-A9<br>bare-metal program<br>(fpga/sw)', 'ext')
    uart = p.box(240, 260, 120, 70, 'UART1<br>MIO 48..49<br>115200 baud', 'ext')
    gp0 = p.box(50, 390, 140, 70, 'M_AXI_GP0<br>(AXI master)', 'ext')
    fclk = p.box(180, 540, 120, 70, 'FCLK_CLK0<br>FCLK_RESET0_N', 'ext')
    ic = p.box(400, 390, 140, 70, 'axi_ic<br>(smartconnect)', 'ext')
    rst = p.box(400, 540, 140, 70, 'rst_ps7<br>(proc_sys_reset)', 'ext')

    pg = p.group(680, 90, 940, 590, 'pqc_ntt_0 = pqc_ntt_axi_bd (Verilog shell) -&gt; pqc_ntt_axi_top')
    axil = p.box(720, 300, 160, 240, 'u_axil<br><b>axil_slave</b><br><br>5 AXI4-Lite channels<br>-&gt; 1 write strobe<br>'
                 '+ 1 read strobe / cycle', 'bus')
    csr = p.box(1010, 300, 160, 240, 'u_csr<br><b>pqc_ntt_csr</b><br><br>register map,<br>done_sticky, ERR,<br>'
                'CYCLES, DIN / DOUT<br>-&gt; stream handshakes', 'bus')
    core = p.box(1400, 300, 180, 240, 'u_core<br><b>ntt_core</b><br><br>NTT / INTT / BASEMUL<br>LOAD / UNLOAD<br>'
                 '2 x 256 x 12 RAM,<br>1 butterfly (bfu)', 'dp')
    p.note(720, 130, 450, 140,
           'Parameters (int): ALGO 0..3 (0 BARRETT, 1 MONT12, 2 SHIFTADD, 3 K2RED),<br>'
           'PRE_REG, MUL_REG, OUT_REG 0..1, RED_PIPE 0..2, SHARE_ADDSUB 0..1,<br>'
           'ROM_OUT_REG 0..1, IMPL 0..1 and FCLK_MHZ (CONFIG register only),<br>'
           'C_S_AXI_ADDR_WIDTH = 12 (4 KB window).<br>'
           'Address: base 0x43C00000, range 0x1000 (create_project.tcl).')
    p.note(1220, 130, 360, 140,
           'Register map (pqc_ntt_csr, 32 bit):<br>0x00 CTRL W: start, op [3:1], bank [4]<br>'
           '0x04 STATUS R &nbsp;0x08 DIN W [11:0]<br>0x0C DOUT R [11:0] &nbsp;0x10 CYCLES R<br>'
           '0x14 VERSION R &nbsp;0x18 ERR R/W1C [4:0]<br>0x1C CONFIG R')
    p.note(720, 570, 860, 90,
           'Path AXI -&gt; core: every ntt_core input comes from axil_slave flip-flops through the pqc_ntt_csr decode '
           '(no AXI input reaches the core combinationally).<br>'
           'DIN write = one s_valid / s_ready handshake (dropped with ERR.din_notready if not ready); '
           'DOUT read = one m_valid / m_ready pop.')

    p.edge(arm, ddr, 'DDR', 'data', s='t', t='b', both=True, lpos=0.5)
    p.edge(arm, uart, 'printf', 'data')
    p.edge(uart, host, 'USB-UART', 'data', s='t', t='b', lpos=0.5)
    p.edge(arm, gp0, 'load / store', 'ctrl', s='b', t='t')
    p.edge(gp0, ic, 'M_AXI_GP0', 'data', both=True)
    p.edge(ic, axil, 's_axi (AXI4-Lite)<br>addr [12], data [32]', 'data', tf=0.52, both=True, lpos=-0.1)
    p.edge(fclk, rst, 'FCLK_RESET0_N', 'ctrl', lpos=-0.3)
    p.edge(rst, pg, 'peripheral_aresetn<br>-&gt; aresetn (rst_n)', 'ctrl', tf=(575 - 90) / 590.0)
    p.edge(fclk, pg, 'FCLK_CLK0 -&gt; aclk (clk)', 'ctrl', s='b', t='b', tf=10 / 940.0,
           pts=[(240, 720), (690, 720)], lpos=-0.2)

    # axil_slave <-> pqc_ntt_csr
    p.edge(axil, csr, 'wr_en, wr_addr [12]', 'ctrl', sf=0.12, tf=0.12)
    p.edge(axil, csr, 'wr_data [32]', 'data', sf=0.32, tf=0.32)
    p.edge(axil, csr, 'rd_en, rd_addr [12]', 'ctrl', sf=0.62, tf=0.62)
    p.edge(csr, axil, 'rd_data [32]', 'data', s='l', t='r', sf=0.85, tf=0.85)
    # pqc_ntt_csr <-> ntt_core
    p.edge(csr, core, 'start, op [3], bank', 'ctrl', sf=0.08, tf=0.08)
    p.edge(core, csr, 'busy, done, result_bank', 'status', s='l', t='r', sf=0.24, tf=0.24)
    p.edge(csr, core, 's_data [12]', 'data', sf=0.42, tf=0.42)
    p.edge(csr, core, 's_valid -&gt; / &lt;- s_ready', 'ctrl', sf=0.56, tf=0.56, both=True)
    p.edge(core, csr, 'm_data [12]', 'data', s='l', t='r', sf=0.76, tf=0.76)
    p.edge(csr, core, 'm_ready -&gt; / &lt;- m_valid', 'ctrl', sf=0.91, tf=0.91, both=True)
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 2 axil_slave
# ---------------------------------------------------------------------------
def axil():
    p = Page('2 axil_slave', 'axil_slave: AXI4-Lite channels -&gt; register access strobes (internal)',
             src(['rtl/l4/axil_slave.sv'], 'ADDR_W = 12 (C_S_AXI_ADDR_WIDTH), DATA_W = 32. '
                 'Handshake flags reset; address / data registers load on their handshake, no reset.'))
    g = p.group(260, 80, 1020, 560, 'axil_slave')
    aw = p.box(330, 130, 190, 80, 'AW buffer (1 entry)<br>aw_full_q, aw_addr_q [12]<br>AWREADY = !aw_full_q', 'bus')
    w = p.box(330, 280, 190, 80, 'W buffer (1 entry)<br>w_full_q, w_data_q [32]<br>WREADY = !w_full_q', 'bus')
    wen = p.box(620, 200, 200, 90, 'write perform<br>wr_en = aw_full_q &amp;&amp; w_full_q<br>&amp;&amp; !bvalid_q', 'ctrl')
    b = p.box(920, 120, 190, 80, 'B response<br>bvalid_q (set by wr_en,<br>clear on BREADY), OKAY', 'bus')
    ar = p.box(330, 450, 190, 80, 'AR buffer (1 entry)<br>ar_full_q, ar_addr_q [12]<br>ARREADY = !ar_full_q', 'bus')
    ren = p.box(620, 450, 200, 80, 'read perform<br>rd_en = ar_full_q &amp;&amp; !rvalid_q', 'ctrl')
    r = p.box(920, 440, 190, 100, 'R response<br>rdata_q [32] (load at rd_en)<br>rvalid_q (clear on RREADY)<br>RRESP = OKAY',
              'bus')
    p.note(260, 760, 330, 60, 'Ignored inputs (AXI4-Lite allows it):<br>s_axi_wstrb_i [4], s_axi_awprot_i [3], '
           's_axi_arprot_i [3]')
    p.note(620, 760, 660, 70, 'Timing: AW+W (or AR) handshake in cycle c, access (wr_en_o / rd_en_o) in c+1, '
           'BVALID / RVALID in c+2. The next AW / W / AR can be captured while a response waits, so responses '
           'stay in request order. rd_data_i is sampled in the rd_en_o cycle (DOUT pop happens once).')

    p.port(aw, 's_axi_awaddr_i [12], s_axi_awvalid_i', 'l', 0.3, 'data', length=230)
    p.port(aw, 's_axi_awready_o', 'l', 0.75, 'ctrl', out=True, length=230)
    p.port(w, 's_axi_wdata_i [32], s_axi_wvalid_i', 'l', 0.3, 'data', length=230)
    p.port(w, 's_axi_wready_o', 'l', 0.75, 'ctrl', out=True, length=230)
    p.port(ar, 's_axi_araddr_i [12], s_axi_arvalid_i', 'l', 0.3, 'data', length=230)
    p.port(ar, 's_axi_arready_o', 'l', 0.75, 'ctrl', out=True, length=230)
    p.port(b, 's_axi_bvalid_o, s_axi_bresp_o [2]', 'r', 0.3, 'ctrl', out=True, length=240)
    p.port(b, 's_axi_bready_i', 'r', 0.75, 'ctrl', length=240)
    p.port(r, 's_axi_rdata_o [32], s_axi_rvalid_o, s_axi_rresp_o [2]', 'r', 0.3, 'data', out=True, length=320)
    p.port(r, 's_axi_rready_i', 'r', 0.8, 'ctrl', length=240)

    p.edge(aw, wen, 'aw_full_q, aw_addr_q', 'ctrl', tf=0.25)
    p.edge(w, wen, 'w_full_q, w_data_q', 'data', tf=0.75)
    p.edge(wen, b, 'wr_en', 'ctrl', s='t', t='l', sf=0.3, pts=[(680, 160)])
    p.edge(b, wen, 'bvalid_q', 'status', s='b', t='r', sf=0.5, tf=0.2, pts=[(1015, 218)])
    p.edge(ar, ren, 'ar_full_q, ar_addr_q', 'ctrl')
    p.edge(ren, r, 'rd_en', 'ctrl', tf=0.2)
    p.edge(r, ren, 'rvalid_q', 'status', s='l', t='r', sf=0.75, tf=0.75)
    free_edge(p, wen, 'r', 0.75, [(870, 268), (870, 380)], (1340, 380),
              'wr_en_o, wr_addr_o [12], wr_data_o [32]', 'data')
    free_edge(p, ren, 'b', 0.5, [], (720, 700), 'rd_en_o, rd_addr_o [12]', 'ctrl')
    free_edge(p, r, 'b', 0.5, [], (1015, 700), 'rd_data_i [32]', 'data', out=False)
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 3 pqc_ntt_csr
# ---------------------------------------------------------------------------
def csr():
    p = Page('3 pqc_ntt_csr', 'pqc_ntt_csr: register file and core handshakes (internal)',
             src(['rtl/l4/pqc_ntt_csr.sv', 'docs/spec/l4_axi.md'], 'ADDR_W = 12. Every action happens in the cycle '
                 'of wr_en_i / rd_en_i; a read sees the state before the write of the same cycle.'))
    p.group(260, 80, 1080, 760, 'pqc_ntt_csr')
    dec = p.box(300, 200, 210, 140, 'address decode<br>wr_idx / rd_idx = addr [11:2]<br>wr_ctrl, wr_din,<br>wr_err, rd_dout',
                'ctrl')
    cmd = p.box(640, 120, 240, 90, 'command<br>op_legal = op in op_e<br>start_acc = wr_ctrl &amp;&amp; start<br>'
                '&amp;&amp; op_legal &amp;&amp; !busy_i', 'ctrl')
    stm = p.box(640, 250, 240, 170, 'stream handshakes<br><br>din_hs = wr_din &amp;&amp; s_ready_i<br><br>'
                'dout_hs = rd_dout &amp;&amp; m_valid_i', 'ctrl')
    done = p.box(360, 470, 150, 60, 'done_sticky_q<br>set done_i, clear CTRL wr', 'mem')
    err = p.box(360, 570, 150, 70, 'err_q [5]<br>set by events, W1C', 'mem')
    cyc = p.box(360, 680, 150, 80, 'cnt_q [32] (start_acc,<br>+1 while busy_i)<br>-&gt; cycles_q [32]', 'mem')
    rmux = p.box(640, 560, 220, 190, 'read mux (rd_idx)<br><br>STATUS = {m_valid_i, s_ready_i,<br>result_bank_i, done_sticky, busy_i}<br>'
                 'DOUT = m_data_i (if m_valid_i)<br>CYCLES, VERSION, ERR, CONFIG<br>else 0', 'dp')
    p.note(920, 560, 380, 110, 'ERR bits: 0 start_busy, 1 din_notready, 2 dout_notvalid, 3 bad_op, 4 din_range '
           '(set by the command and stream decode; set wins over W1C).<br>done_sticky is not cleared by a start '
           'with an illegal op.')
    p.note(920, 690, 380, 80, 'Constants: VERSION = {16\'h4E54, BFU_LATENCY [8], ALGO [8]}<br>'
           'CONFIG = {FCLK_MHZ [23:16], OUT_REG, RED_PIPE [2], MUL_REG, PRE_REG, ROM_OUT_REG, SHARE_ADDSUB, IMPL}')

    p.port(dec, 'wr_en_i, wr_addr_i [12]', 'l', 0.2, 'ctrl', length=180)
    p.port(dec, 'wr_data_i [32]', 'l', 0.5, 'data', length=180)
    p.port(dec, 'rd_en_i, rd_addr_i [12]', 'l', 0.8, 'ctrl', length=180)
    p.port(rmux, 'rd_data_o [32]', 'b', 0.5, 'data', out=True, length=130)
    p.port(cmd, 'start_o, op_o [3], bank_o', 'r', 0.3, 'ctrl', out=True, length=520)
    p.port(cmd, 'busy_i', 'r', 0.75, 'status', length=520)
    p.port(stm, 's_valid_o, s_data_o [12]', 'r', 0.15, 'data', out=True, length=520)
    p.port(stm, 's_ready_i', 'r', 0.38, 'ctrl', length=520)
    p.port(stm, 'm_ready_o', 'r', 0.62, 'ctrl', out=True, length=520)
    p.port(stm, 'm_valid_i, m_data_i [12]', 'r', 0.85, 'data', length=520)
    free_edge(p, done, 'r', 0.3, [(1400, 488)], (1400, 488), 'done_i, result_bank_i', 'status', out=False)

    p.edge(dec, cmd, 'wr_ctrl, wr_data [4:0]', 'ctrl', s='t', t='l', sf=0.5, pts=[(405, 165)])
    p.edge(dec, stm, 'wr_din, rd_dout,<br>wr_data [11:0]', 'ctrl', sf=0.57, tf=0.24)
    free_edge(p, err, 'l', 0.5, [(325, 605)], (325, 340), 'wr_err (W1C)', 'ctrl', out=False)
    p.edge(done, rmux, 'done_sticky', 'status', sf=0.75, tf=0.1, pts=[(590, 515), (590, 579)])
    p.edge(err, rmux, 'ERR', 'status', tf=0.2, sf=0.5, pts=[(600, 605), (600, 598)])
    p.edge(cyc, rmux, 'CYCLES [32]', 'data', sf=0.5, tf=0.68)
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 4 ntt_core
# ---------------------------------------------------------------------------
def core():
    p = Page('4 ntt_core', 'ntt_core: L3 core, sub-modules and datapath glue',
             src(['rtl/l3/ntt_core.sv', 'rtl/l2/ntt_l2_pkg.sv'], 'Glue registers have no reset and load by enable. '
                 'BFU_LATENCY = PRE_REG + MUL_REG + RED_PIPE + OUT_REG, ROM_LAT = ROM_OUT_REG, RAM_LAT = 1.'))
    p.group(200, 80, 1400, 820, '')
    p.text(210, 86, 200, 20, 'ntt_core', fs=12, bold=True)
    ctl = p.box(560, 120, 430, 80, '<b>u_ctrl: ntt_ctrl</b><br>schedule FSM, address / zeta / select generation '
                '(pure control)', 'ctrl')
    b0 = p.box(300, 300, 170, 110, 'u_bank0: coef_ram<br>256 x 12, true dual port<br>LATENCY 1', 'mem')
    b1 = p.box(300, 480, 170, 110, 'u_bank1: coef_ram<br>256 x 12, true dual port<br>LATENCY 1', 'mem')
    rr = p.box(560, 300, 170, 70, 'R0, R1<br>2 x 12 (tmp_ld [1:0])', 'mem')
    rds = p.box(560, 420, 170, 170, 'rd_bank select:<br>rdata_a / rdata_b<br>of bank rd_bank<br><br>'
                'A0, A1 (bank0), B0, B1 (bank1)<br>4 x 12 regs (opnd_ld)', 'dp')
    rom = p.box(560, 650, 170, 90, 'u_rom: zeta_rom<br>zeta / gamma / K2 of ALGO<br>LATENCY = ROM_OUT_REG', 'mem')
    mux = p.box(800, 300, 150, 440, 'bfu input muxes<br><br>a 3:1<br>RAM | ZERO | R0<br><br>b 5:1<br>RAM | A0 | A1<br>'
                '| R0 | R1<br><br>z 3:1<br>ROM | B0 | B1', 'dp')
    bfu = p.box(1030, 380, 170, 240, '<b>u_bfu: bfu</b><br>CT / GS butterfly<br>1 mod_mul<br><br>LATENCY =<br>'
                'PRE_REG + MUL_REG<br>+ RED_PIPE + OUT_REG', 'dp')
    wm = p.box(1290, 380, 150, 80, 'wdata_a mux 2:1<br>bfu x_o | s_data_i<br>(ram_wsrc)', 'dp')
    p.note(1410, 560, 180, 160, 'R1 is built only when the basemul program has 7 ops (MONT12, K2RED; g_r1).<br>'
           'Both banks share wdata_a / wdata_b; ntt_ctrl enables one bank per port.')

    # control
    p.edge(ctl, b0, 'ram_en/we/addr_a/b [0]<br>(addr [8])', 'ctrl', s='l', t='t', sf=0.3, tf=0.5, pts=[(385, 144)])
    p.edge(ctl, b1, 'ram_en/we/addr_a/b [1]', 'ctrl', s='l', t='l', sf=0.7, tf=0.18,
           pts=[(230, 176), (230, 500)], lpos=-0.75)
    p.edge(ctl, rom, 'rom_en, rom_kind [2], rom_addr [7]', 'ctrl', s='l', t='b', sf=0.5, tf=0.5,
           pts=[(215, 160), (215, 870), (645, 870)], lpos=0.55)
    p.edge(ctl, rr, 'tmp_ld [2]', 'ctrl', s='b', t='t', sf=(700 - 560) / 430.0, tf=(700 - 560) / 170.0, lpos=-0.6)
    p.edge(ctl, rds, 'rd_bank, opnd_ld', 'ctrl', s='b', t='r', sf=(760 - 560) / 430.0, tf=0.12,
           pts=[(760, 440)], lpos=0.5)
    p.edge(ctl, mux, 'bfu_a/b/z_sel', 'ctrl', s='b', t='t', sf=(875 - 560) / 430.0, tf=0.5, lpos=-0.6)
    p.edge(ctl, bfu, 'bfu_valid, bfu_mode', 'ctrl', s='b', t='t', sf=(940 - 560) / 430.0, tf=0.5,
           pts=[(940, 230), (1115, 230)], lpos=0.3)
    p.edge(ctl, wm, 'ram_wsrc', 'ctrl', s='b', t='t', sf=(970 - 560) / 430.0, tf=0.5,
           pts=[(970, 250), (1365, 250)], lpos=0.6)
    # read side
    p.edge(b0, rds, 'rdata_a/b [12]', 'data', sf=0.82, tf=0.18, pts=[(520, 390), (520, 451)])
    p.edge(b1, rds, 'rdata_a/b [12]', 'data', sf=0.36, tf=(520 - 420) / 170.0)
    p.edge(rr, mux, 'R0, R1', 'data', sf=0.5, tf=(335 - 300) / 440.0)
    p.edge(rds, mux, 'rdata, A0, A1,<br>B0, B1 [12]', 'data', sf=(480 - 420) / 170.0, tf=(480 - 300) / 440.0)
    p.edge(rom, mux, 'data_o [12]', 'data', lpos=-0.6, sf=0.5, tf=(695 - 300) / 440.0)
    p.edge(mux, bfu, 'a_i [12]', 'data', sf=(430 - 300) / 440.0, tf=(430 - 380) / 240.0)
    p.edge(mux, bfu, 'b_i [12]', 'data', sf=(500 - 300) / 440.0, tf=(500 - 380) / 240.0)
    p.edge(mux, bfu, 'z_i [12]', 'data', sf=(570 - 300) / 440.0, tf=(570 - 380) / 240.0)
    # write side
    p.edge(bfu, wm, 'x_o [12]', 'data', sf=(410 - 380) / 240.0, tf=(410 - 380) / 80.0)
    p.edge(bfu, rr, 'x_o -&gt; R0 / R1', 'data', s='t', t='t', sf=0.3, tf=(645 - 560) / 170.0,
           pts=[(1081, 280), (645, 280)], lpos=-0.7)
    p.edge(wm, b0, 'wdata_a [12]', 'data', s='b', t='l', tf=0.5,
           pts=[(1365, 850), (250, 850), (250, 355)], lpos=0.3)
    p.edge(wm, b1, '', 'data', s='b', t='l', tf=0.5, pts=[(1365, 850), (250, 850), (250, 535)])
    p.edge(bfu, b0, 'y_o = wdata_b [12]', 'data', s='b', t='l', sf=0.7, tf=0.73,
           pts=[(1149, 825), (270, 825), (270, 380)], lpos=0.25)
    p.edge(bfu, b1, '', 'data', s='b', t='l', sf=0.7, tf=0.73, pts=[(1149, 825), (270, 825), (270, 560)])
    # ports
    p.port(ctl, 'start_i, op_i [3], bank_i', 't', 0.2, 'ctrl', length=60)
    p.port(ctl, 'busy_o, done_o, result_bank_o', 't', 0.7, 'status', out=True, length=60)
    p.port(ctl, 's_valid_i / s_ready_o', 'r', 0.3, 'ctrl', length=670)
    p.port(ctl, 'm_valid_o / m_ready_i', 'r', 0.7, 'ctrl', out=True, length=670)
    p.port(wm, 's_data_i [12]', 'r', 0.75, 'data', length=220)
    free_edge(p, rds, 'r', 0.9, [(775, 573), (775, 885)], (1660, 885), 'm_data_o [12] = rdata_a [rd_bank]', 'data')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 5 ntt_ctrl
# ---------------------------------------------------------------------------
def ctrl():
    p = Page('5 ntt_ctrl', 'ntt_ctrl: schedule controller (internal)',
             src(['rtl/l2/ntt_ctrl.sv'], 'D_EXEC = RAM_LAT = 1, D_ROM = RAM_LAT - ROM_LAT, D_WB = RAM_LAT + BFU_LATENCY, '
                 'SLOT = BFU_LATENCY + 1. Control registers and delay lines are reset.'))
    p.group(240, 80, 1360, 760, 'ntt_ctrl')
    fsm = p.box(300, 130, 200, 180, '<b>FSM state_q [3]</b><br>S_IDLE, S_LOAD,<br>S_UNLOAD, S_XF,<br>S_XGAP, S_BMRD,<br>'
                'S_BM, S_DRAIN<br>op_q, bank_q', 'ctrl')
    cnt = p.box(580, 130, 220, 160, '<b>counters</b><br>step_q [7] (butterfly / pair)<br>layer_q [3], mask_q [7]<br>'
                'zeta_q [7], cnt_q [9]<br>opi_q [3], slot_q<br>wait_q, ovld_q', 'ctrl')
    adr = p.box(580, 360, 220, 100, '<b>NTT / INTT address</b><br>len8 = mask + 1<br>xf_addr0 = step with 0 at log2 len<br>'
                'xf_addr1 = xf_addr0 | len8', 'ctrl')
    bmp = p.box(580, 510, 220, 100, '<b>basemul program</b> bm_op(opi_q)<br>{a_sel, b_sel, z src, dst}<br>'
                '5 ops (S = 1) or 7 ops (S != 1)', 'ctrl')
    iss = p.box(890, 300, 200, 220, '<b>issue stage (I)</b><br>iss_rd_v, iss_rd_b,<br>iss_rd_all, iss_rd_bank,<br>'
                'iss_addr0/1 [8]<br><br>iss_ex (exec_t)<br>iss_rom (rom_cmd_t)<br>iss_wb (wb_t)', 'ctrl')
    exd = p.box(1170, 170, 170, 70, 'ex_dl [D_EXEC]<br>-&gt; ex (cycle E)', 'ctrl')
    rmd = p.box(1170, 300, 170, 70, 'rom_dl [D_ROM]<br>-&gt; rc (cycle E - ROM_LAT)', 'ctrl')
    wbd = p.box(1170, 430, 170, 70, 'wb_dl [D_WB]<br>-&gt; wb (cycle W)', 'ctrl')
    out = p.box(890, 620, 200, 120, '<b>bank port decode</b><br>per bank k: rd_k, ld_k,<br>wa_k, wb_k -&gt; en / we /<br>'
                'addr of port A, B', 'ctrl')
    p.note(300, 660, 500, 140, 'NTT / INTT: layer l reads bank bank_q ^ l[0] and writes the other bank, 128 butterflies '
           'per layer at consecutive cycles; S_XGAP waits D_WB cycles at a layer boundary.<br>BASEMUL: S_BMRD reads pair 0, '
           'ops issue every SLOT cycles, the next pair is read in the last cycle before its op 0.<br>'
           'LOAD: s_ready_o = 1, each handshake writes bank_i[cnt]. UNLOAD: read-ahead through the RAM output '
           'register (m_valid_o = ovld_q).')

    p.port(fsm, 'start_i, op_i [3], bank_i', 'l', 0.2, 'ctrl', length=170)
    p.port(fsm, 's_valid_i, m_ready_i', 'l', 0.45, 'ctrl', length=170)
    p.port(fsm, 'busy_o, done_o, result_bank_o,<br>s_ready_o, m_valid_o', 'l', 0.8, 'status', out=True, length=170)
    p.port(exd, 'bfu_valid_o, bfu_mode_o, bfu_a/b/z_sel_o,<br>rd_bank_o, opnd_ld_o', 'r', 0.5, 'ctrl', out=True,
           length=330)
    p.port(rmd, 'rom_en_o, rom_kind_o [2], rom_addr_o [7]', 'r', 0.5, 'ctrl', out=True, length=330)
    p.port(wbd, 'tmp_ld_o [2]', 'r', 0.5, 'ctrl', out=True, length=330)
    p.port(out, 'ram_en_a_o / ram_we_a_o [2], ram_addr_a_o [2][8],<br>ram_en_b_o / ram_we_b_o [2], '
           'ram_addr_b_o [2][8], ram_wsrc_o', 'r', 0.5, 'ctrl', out=True, length=580)

    p.edge(fsm, cnt, 'state_q, op_q', 'ctrl', sf=0.3, tf=(184 - 130) / 160.0)
    p.edge(cnt, fsm, 'grp_end, layer_end,<br>bm_last, wait_q', 'status', s='l', t='r', sf=0.6, tf=(226 - 130) / 180.0)
    p.edge(cnt, adr, 'step_q, mask_q', 'ctrl', s='b', t='t', sf=0.35, tf=0.35)
    p.edge(cnt, bmp, 'opi_q', 'ctrl', s='l', t='l', sf=0.9, tf=0.5, pts=[(555, 274), (555, 560)])
    p.edge(cnt, iss, 'zeta_q, step_q, cnt_q, slot_q', 'ctrl', s='r', t='t', sf=0.5, tf=0.5, pts=[(990, 210)])
    p.edge(adr, iss, 'xf_addr0/1 [8]', 'ctrl', tf=0.45)
    p.edge(bmp, iss, 'bop', 'ctrl', tf=0.85, pts=[(850, 560), (850, 487)])
    p.edge(iss, exd, 'iss_ex', 'ctrl', sf=0.15, tf=0.5, pts=[(1130, 333), (1130, 205)])
    p.edge(iss, rmd, 'iss_rom', 'ctrl', sf=0.17, tf=0.5, pts=[(1140, 337), (1140, 335)])
    p.edge(iss, wbd, 'iss_wb', 'ctrl', sf=0.75, tf=0.5, pts=[(1130, 465), (1130, 465)])
    p.edge(iss, out, 'iss read (cycle I)', 'ctrl', s='b', t='t', sf=0.5, tf=0.5)
    p.edge(wbd, out, 'wb write (cycle W)', 'ctrl', s='b', t='r', sf=0.5, tf=0.3, pts=[(1255, 656)])
    p.edge(fsm, out, 'ld_we (LOAD), ul_rd', 'ctrl', s='b', t='l', sf=0.3, tf=0.5, pts=[(380, 630), (860, 630), (860, 680)])
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 6 memory: coef_ram and zeta_rom
# ---------------------------------------------------------------------------
def memory():
    p = Page('6 memory', 'Memory: coef_ram (x2) and zeta_rom (internal)',
             src(['rtl/l2/coef_ram.sv', 'rtl/l2/zeta_rom.sv', 'rtl/l2/rom/zeta_rom_pkg.sv', 'rtl/l2/ntt_l2_pkg.sv'],
                 'N_COEF = 256, RAM_AW = 8, ROM_DEPTH = 128, ROM_AW = 7, COEF_W = 12.'))
    p.group(240, 80, 1000, 330, 'coef_ram (DEPTH = 256, AW = 8), instances u_bank0, u_bank1')
    pa = p.box(320, 160, 200, 80, 'port A process<br>en_a_i: we_a_i ? write : read', 'ctrl')
    pb = p.box(320, 290, 200, 80, 'port B process<br>en_b_i: we_b_i ? write : read', 'ctrl')
    mem = p.box(620, 190, 200, 140, 'mem [256]<br>256 x 12 bit<br>(inferred true dual port;<br>ASIC: SRAM macro)', 'mem')
    ra = p.box(920, 160, 160, 70, 'rdata_a_q [12]<br>(no change on write)', 'mem')
    rb = p.box(920, 290, 160, 70, 'rdata_b_q [12]<br>(no change on write)', 'mem')
    p.port(pa, 'en_a_i, we_a_i, addr_a_i [8]', 'l', 0.3, 'ctrl', length=150)
    p.port(pa, 'wdata_a_i [12]', 'l', 0.75, 'data', length=150)
    p.port(pb, 'en_b_i, we_b_i, addr_b_i [8]', 'l', 0.3, 'ctrl', length=150)
    p.port(pb, 'wdata_b_i [12]', 'l', 0.75, 'data', length=150)
    p.port(ra, 'rdata_a_o [12]', 'r', 0.5, 'data', out=True, length=200)
    p.port(rb, 'rdata_b_o [12]', 'r', 0.5, 'data', out=True, length=200)
    p.edge(pa, mem, 'write [12]', 'data', tf=0.2)
    p.edge(pb, mem, 'write [12]', 'data', tf=0.8)
    p.edge(mem, ra, 'read A', 'data', sf=0.2, tf=0.6)
    p.edge(mem, rb, 'read B', 'data', sf=0.8, tf=0.4)

    p.group(240, 480, 1000, 330, '')
    p.text(250, 486, 700, 20, 'zeta_rom (ALGO, OUT_REG = ROM_OUT_REG, default 1), instance u_rom', fs=12, bold=True)
    tz = p.box(320, 530, 200, 70, 'ZETA_T [128] x 12<br>zeta * S^-1 mod q', 'mem')
    tg = p.box(320, 630, 200, 70, 'GAMMA_T [128] x 12<br>gamma (S = 1) / gamma * S^-2', 'mem')
    tk = p.box(320, 730, 200, 50, 'K2_C [12] = S^-2 mod q', 'mem')
    km = p.box(620, 600, 160, 100, 'kind mux<br>ROM_ZETA / ROM_GAMMA<br>/ ROM_K2', 'dp')
    dq = p.box(880, 610, 170, 80, 'data_q [12]<br>(OUT_REG = 1, load on en_i,<br>no reset)', 'mem')
    p.port(km, 'kind_i [2], addr_i [7]', 't', 0.5, 'ctrl', length=160)
    p.port(dq, 'en_i', 't', 0.5, 'ctrl', length=170)
    p.port(dq, 'data_o [12]', 'r', 0.5, 'data', out=True, length=250)
    p.edge(tz, km, 'zeta [12]', 'data', tf=0.2)
    p.edge(tg, km, 'gamma [12]', 'data', tf=0.5)
    p.edge(tk, km, 'K2 [12]', 'data', tf=0.85)
    p.edge(km, dq, 'rd [12]', 'data')
    p.note(260, 830, 960, 50, 'Tables of the selected ALGO only (zeta_rom_pkg, generated by rtl/l2/rom/gen_rom_pkg.py from '
           'golden-model dumps). S = 1 (BARRETT, SHIFTADD), 2^-12 (MONT12), 169 (K2RED). OUT_REG = 0: data_o = rd '
           'combinationally, en_i unused.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 7 bfu
# ---------------------------------------------------------------------------
def bfu():
    p = Page('7 bfu', 'bfu: unified CT / GS butterfly (internal, SHARE_ADDSUB = 0)',
             src(['rtl/l1/bfu.sv'], 'LATENCY = PRE_REG + MUL_REG + RED_PIPE + OUT_REG (CT and GS). '
                 'All L0 instances PIPE = 0. CT: x = a + bz, y = a - bz. GS: x = (a + b)/2, y = (b - a) z / 2.'))
    p.group(240, 100, 1420, 540, 'bfu')
    ad = p.box(300, 150, 150, 70, 'u_add_pre: mod_add<br>s = a + b (GS)', 'dp')
    sb = p.box(300, 270, 150, 70, 'u_sub_pre: mod_sub<br>d = b - a (GS)', 'dp')
    mx = p.box(520, 200, 140, 100, 'pre mux<br>u = GS ? d : b<br>p = GS ? s : a', 'dp')
    pr = p.box(720, 210, 110, 80, 'PRE_REG<br>(0..1)<br>u, z, p, mode', 'dp')
    ml = p.box(900, 160, 150, 80, 'u_mul: mod_mul<br>m = u * z * S mod q<br>MUL_REG + RED_PIPE', 'dp')
    dl = p.box(900, 290, 150, 70, 'delay line dl_p, dl_m<br>[MUL_REG + RED_PIPE]', 'dp')
    ap = p.box(1120, 130, 150, 60, 'u_add_post<br>x = p + m (CT)', 'dp')
    sp = p.box(1120, 210, 150, 60, 'u_sub_post<br>y = p - m (CT)', 'dp')
    hx = p.box(1120, 300, 150, 60, 'u_half_x: mod_half<br>x = p / 2 (GS)', 'dp')
    hy = p.box(1120, 380, 150, 60, 'u_half_y: mod_half<br>y = m / 2 (GS)', 'dp')
    om = p.box(1330, 230, 110, 100, 'out mux<br>(mode_m)<br>x_post, y_post', 'dp')
    oreg = p.box(1500, 240, 110, 80, 'OUT_REG<br>(0..1)<br>x, y, valid', 'dp')
    vv = p.box(720, 470, 470, 60, 'valid chain (reset): valid_i -&gt; PRE_REG valid -&gt; mod_mul valid_o (valid_m) '
               '-&gt; OUT_REG valid', 'ctrl')
    p.note(300, 560, 820, 60, 'SHARE_ADDSUB = 1: one mod_add / mod_sub pair shared by the GS pre stage and the CT post stage '
           '(input muxes, sel_post = valid_m && CT), needs PRE_REG + MUL_REG + RED_PIPE &gt;= 1 and a drained pipeline '
           'between a CT and a later GS input (assertion L1_SHARE).')

    p.port(ad, 'a_i, b_i [12]', 'l', 0.5, 'data', length=120)
    p.port(sb, 'a_i, b_i [12]', 'l', 0.5, 'data', length=120)
    p.port(mx, 'mode_i', 't', 0.5, 'ctrl', length=120)
    p.port(pr, 'z_i [12]', 't', 0.5, 'data', length=130)
    p.port(vv, 'valid_i', 'l', 0.5, 'ctrl', length=540)
    p.port(oreg, 'x_o, y_o [12]', 'r', 0.35, 'data', out=True, length=100)
    p.port(oreg, 'valid_o', 'r', 0.8, 'ctrl', out=True, length=100)
    p.edge(ad, mx, 's [12]', 'data', tf=0.25)
    p.edge(sb, mx, 'd [12]', 'data', tf=0.75)
    p.edge(mx, pr, 'u, p [12]', 'data')
    p.edge(pr, ml, 'u_s1, z_s1 [12]', 'data', sf=0.3, tf=0.5, pts=[(865, 234), (865, 200)])
    p.edge(pr, dl, 'p_s1 [12], mode', 'data', sf=0.75, tf=0.5, pts=[(865, 270), (865, 325)])
    p.edge(ml, ap, 'm_m [12]', 'data', sf=0.5, tf=0.33, pts=[(1070, 200), (1070, 150)])
    p.edge(ml, sp, '', 'data', sf=0.5, tf=0.25, pts=[(1070, 200), (1070, 225)])
    p.edge(ml, hy, '', 'data', sf=0.5, tf=0.5, pts=[(1070, 200), (1070, 410)])
    p.edge(dl, ap, 'p_m [12]', 'data', sf=0.5, tf=0.75, pts=[(1090, 325), (1090, 175)], lpos=0.3)
    p.edge(dl, sp, '', 'data', sf=0.5, tf=0.67, pts=[(1090, 325), (1090, 250)])
    p.edge(dl, hx, '', 'data', sf=0.5, tf=(325 - 300) / 60.0)
    p.edge(ap, om, 'sum_post', 'data', tf=0.15, pts=[(1300, 160), (1300, 245)])
    p.edge(sp, om, 'diff_post', 'data', tf=0.35)
    p.edge(hx, om, 'hx_post', 'data', tf=0.65, pts=[(1300, 330), (1300, 295)])
    p.edge(hy, om, 'hy_post', 'data', tf=0.9, pts=[(1310, 410), (1310, 320)])
    p.edge(om, oreg, 'x_post, y_post', 'data')
    p.legend(1760, 90)
    return p


# ---------------------------------------------------------------------------
# 8 mod_mul and the small L0 modules
# ---------------------------------------------------------------------------
def l0():
    p = Page('8 mod_mul, L0', 'mod_mul, mod_red dispatch, mod_add / mod_sub / mod_half (internal)',
             src(['rtl/l0/mod_mul.sv', 'rtl/l0/mod_red.sv', 'rtl/l0/mod_add.sv', 'rtl/l0/mod_sub.sv',
                  'rtl/l0/mod_half.sv', 'hls/l0/README.md'], 'Q = 3329, COEF_W = 12, PROD_W = 24.'))
    p.group(240, 80, 1180, 330, 'mod_mul (ALGO, MUL_REG 0..1, RED_PIPE 0..2), LATENCY = MUL_REG + RED_PIPE')
    mu = p.box(300, 170, 150, 70, 'prod_a = a * b<br>12 x 12 -&gt; [24]', 'dp')
    mr = p.box(530, 170, 130, 70, 'MUL_REG<br>prod_q [24]<br>(0..1)', 'dp')
    p.group(740, 120, 640, 260, 'u_red: mod_red (ALGO, PIPE = RED_PIPE), wrapper')
    vb = p.box(780, 160, 180, 40, 'mod_red_barrett (ALGO 0)', 'dp')
    vm = p.box(780, 215, 180, 40, 'mod_red_mont12 (ALGO 1)', 'dp')
    vs = p.box(780, 270, 180, 40, 'mod_red_shiftadd (ALGO 2)', 'dp')
    vk = p.box(780, 325, 180, 40, 'mod_red_k2red (ALGO 3)', 'dp')
    p.note(1010, 160, 340, 200, 'One variant is generated by ALGO; same ports, LATENCY = PIPE.<br>Output x * S mod q, '
           'S = 1, 2^-12, 1, 169 (not removed: ROM pre-scaling and the basemul K2 op compensate).<br>'
           'Variant internals: pages 9..12.<br>HLS alternative: hls/l0/wrap/mod_red.sv, mod_mul.sv have the same '
           'module names and ports around Catapult CCORE builds (latency 0 / 1 / 2).')
    p.port(mu, 'a_i, b_i [12]', 'l', 0.4, 'data', length=150)
    p.port(mr, 'valid_i', 't', 0.5, 'ctrl', length=80)
    p.edge(mu, mr, 'prod_a [24]', 'data')
    p.edge(mr, vb, 'x_i [24]', 'data', sf=0.5, tf=0.5, pts=[(710, 205), (710, 180)])
    p.edge(mr, vm, '', 'data', sf=0.5, tf=0.5, pts=[(710, 205), (710, 235)])
    p.edge(mr, vs, '', 'data', sf=0.5, tf=0.5, pts=[(710, 205), (710, 290)])
    p.edge(mr, vk, '', 'data', sf=0.5, tf=0.5, pts=[(710, 205), (710, 345)])
    p.port(vk, 'p_o [12], valid_o', 'b', 0.5, 'data', out=True, length=110)

    def row(y, name, steps, iname, oname):
        p.group(240, y, 1180, 120, name)
        ids = []
        for i, t in enumerate(steps):
            ids.append(p.box(420 + i * 240, y + 35, 170, 60, t, 'dp'))
        for a, b2 in zip(ids, ids[1:]):
            p.edge(a, b2, '', 'data')
        p.port(ids[0], iname, 'l', 0.5, 'data', length=220)
        p.port(ids[-1], oname, 'r', 0.5, 'data', out=True, length=150)

    row(470, 'mod_add (PIPE 0..1)', ['s = a + b<br>[12:0]', 'd = s - Q<br>s14', 'r = d &lt; 0 ? s : d',
                                     'PIPE reg (opt)'], 'a_i, b_i [12]', 'sum_o [12]')
    row(620, 'mod_sub (PIPE 0..1)', ['d = a - b<br>s13', 'c = d + Q<br>[12:0]', 'r = d &lt; 0 ? c : d',
                                     'PIPE reg (opt)'], 'a_i, b_i [12]', 'diff_o [12]')
    row(770, 'mod_half (PIPE 0..1)', ['x &gt;&gt; 1', 'h = (x &gt;&gt; 1) +<br>(x[0] ? 1665 : 0)', 'PIPE reg (opt)'],
        'x_i [12]', 'h_o [12]')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 9..12 mod_red variants
# ---------------------------------------------------------------------------
def red_page(num, name, title, files, a_steps, mid, b_steps, note, bypass=None):
    """a_steps / b_steps: (label, out label) per box; mid: label of the PIPE = 2 register."""
    p = Page('%d %s' % (num, name), '%s: %s (internal)' % (name, title),
             src(files, 'PIPE = 0: combinational; 1: output register; 2: mid register + output register. '
                 'Valid registers reset, data registers enabled by valid, no reset.'))
    n = len(a_steps) + len(b_steps) + 2
    w, gap = 140, 60
    p.group(220, 80, 140 + n * (w + gap), 330, '%s (PIPE 0..2), LATENCY = PIPE' % name)
    x = 300
    ids, outs = [], []
    for lab, ol in a_steps:
        ids.append(p.box(x, 160, w, 80, lab, 'dp'))
        outs.append(ol)
        x += w + gap
    ids.append(p.box(x, 160, w, 80, '<b>mid reg</b> (PIPE = 2)<br>' + mid, 'dp'))
    outs.append('')
    x += w + gap
    for lab, ol in b_steps:
        ids.append(p.box(x, 160, w, 80, lab, 'dp'))
        outs.append(ol)
        x += w + gap
    ids.append(p.box(x, 160, w, 80, '<b>out reg</b> (PIPE &gt;= 1)<br>r_q [12]', 'dp'))
    for i in range(len(ids) - 1):
        p.edge(ids[i], ids[i + 1], outs[i], 'data')
    p.port(ids[0], 'x_i [24]', 'l', 0.5, 'data', length=130)
    p.port(ids[-1], 'r_o [12]', 'r', 0.5, 'data', out=True, length=110)
    if bypass:
        lab1, di, lab2 = bypass
        mi_ = len(a_steps)
        x0 = 265
        xm = 300 + mi_ * (w + gap) + w // 2
        x1 = 300 + di * (w + gap) + w // 2
        free_edge(p, ids[mi_], 't', 0.5, [(xm, 125), (x0, 125)], (x0, 200), lab1, 'data', out=False)
        p.edge(ids[mi_], ids[di], lab2, 'data', s='t', t='t', pts=[(xm + 20, 135), (x1, 135)], sf=0.64)
    mi = len(a_steps)
    vm = p.box(300 + mi * (w + gap), 320, w, 60, 'valid_q (mid)<br>PIPE = 2', 'ctrl')
    vo = p.box(300 + (n - 1) * (w + gap), 320, w, 60, 'valid_q (out)<br>PIPE &gt;= 1', 'ctrl')
    p.port(vm, 'valid_i', 'l', 0.5, 'ctrl', length=300 + mi * (w + gap) - 170)
    p.edge(vm, vo, 'valid_b', 'ctrl')
    p.port(vo, 'valid_o', 'r', 0.5, 'ctrl', out=True, length=110)
    p.note(300, 470, 1100, 60, note)
    p.legend(220 + 140 + n * (w + gap) + 60, 90)
    return p


def reds():
    pages = []
    pages.append(red_page(
        9, 'mod_red_barrett', 'r = x mod Q, Barrett k = 24', ['rtl/l0/mod_red_barrett.sv'],
        [('xm = x * M<br>M = 5039<br>(written *)', 'xm [37]'), ('qhat = xm &gt;&gt; 24', 'qhat [13]')],
        'qhat_q [13], xlo_q [14]',
        [('qq = qhat * Q<br>mod 2^14<br>(shift-add, 4 terms)', 'qq [14]'), ('r = xlo - qq<br>mod 2^14, [0, 2Q)', 'r [14]'),
         ('d = r - Q', 'd s14'), ('select<br>d &lt; 0 ? r : d', 'res [12]')],
        'Stage A = wide constant multiply (quotient estimate), stage B = remainder and one conditional subtraction. '
        'xlo = x[13:0] bypasses stage A (registered as xlo_q when PIPE = 2).',
        bypass=('xlo = x [13:0]', 4, 'xlo_b [14]')))
    pages.append(red_page(
        10, 'mod_red_mont12', 'r = x * 2^-12 mod Q, Montgomery R = 2^12', ['rtl/l0/mod_red_mont12.sv'],
        [('xl = x [11:0]', 'xl [12]'), ('t = -(xl + xl&lt;&lt;8<br>+ xl&lt;&lt;9) mod 2^12<br>(= xl * q\')', 't [12]')],
        't_q [12], x_q [24]',
        [('tq = t * Q<br>(shift-add, 4 terms)', 'tq [24]'), ('s = x + tq', 's [25]'), ('u = s &gt;&gt; 12<br>[0, 2Q)', 'u [13]'),
         ('d = u - Q', 'd s14'), ('select<br>d &lt; 0 ? u : d', 'res [12]')],
        'q\' = -Q^-1 mod 2^12 = 3327 (xl * 769 then negated). Domain x_i in [0, Q * 2^12). Output carries S = 2^-12 '
        '(2704 mod Q). x bypasses stage A (x_q [24] when PIPE = 2).',
        bypass=('x [24]', 4, 'x_b [24]')))
    pages.append(red_page(
        11, 'mod_red_shiftadd', 'r = x mod Q by 2^12 = 2^9 + 2^8 - 1 folding', ['rtl/l0/mod_red_shiftadd.sv'],
        [('y1 = fold(x)<br>h = x [23:12]', 'y1 [22]'), ('y2 = fold(y1)<br>h = y1 [21:12]', 'y2 [20]'),
         ('y3 = fold(y2)<br>h = y2 [19:12]', 'y3 [17]')],
        'y3_q [17]',
        [('y4 = fold(y3)<br>h = y3 [16:12]', 'y4 [15]'), ('y5 = fold(y4)<br>h = y4 [14:12]', 'y5 [14]'),
         ('d1 = y5 - Q<br>d2 = y5 - 2Q', 'd1, d2 s15'), ('select 3:1<br>d2, d1, y5', 'res [12]')],
        'fold(y) = (h &lt;&lt; 9) + (h &lt;&lt; 8) - h + l with y = h * 2^12 + l; no multiplier. Domain [0, 2^24).'))
    pages.append(red_page(
        12, 'mod_red_k2red', 'r = 169 * x mod Q, K2-RED (Q = 13 * 2^8 + 1)', ['rtl/l0/mod_red_k2red.sv'],
        [('c0 = x [7:0]<br>c1 = x [23:8]', 'c0 [8], c1 [16]'), ('r1 = 13 * c0 - c1<br>(shift-add)', 'r1 s17')],
        'r1_q [17]',
        [('r1_0 = r1 [7:0]<br>r1_1 = r1 &gt;&gt;&gt; 8', 'r1_0 [8], r1_1 s9'), ('r2 = 13 * r1_0 - r1_1', 'r2 s13'),
         ('p = r2 + Q<br>d = r2 - Q', 'p, d s13'), ('select<br>r2 &lt; 0 ? p :<br>d &lt; 0 ? r2 : d', 'res [12]')],
        'Two K-RED steps give k^2 * x = 169 * x mod Q (S = 169, removed by ROM pre-scaling / the basemul K2 op). '
        'Domain [0, 2^24).'))
    return pages


def jumps(pages):
    """Draw a small arc where two edges cross (drawio_arch has no option for it)."""
    for pg in pages:
        pg.cells = [c.replace('edgeStyle=orthogonalEdgeStyle;', 'edgeStyle=orthogonalEdgeStyle;jumpStyle=arc;jumpSize=8;')
                    for c in pg.cells]
    return pages


if __name__ == '__main__':
    write(sys.argv[1], jumps([top(), axil(), csr(), core(), ctrl(), memory(), bfu(), l0()] + reds()))
