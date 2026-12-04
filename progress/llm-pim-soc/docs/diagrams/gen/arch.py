#!/usr/bin/env python3
"""llm-pim-soc architecture diagram spec (hw-arch-drawio).

  python3 arch.py <out.drawio>        (from docs/diagrams: python3 gen/arch.py architecture.drawio)

Pages (system first, then the L4 tops, the shared IP frame, each IP top and the modules below it
that have an internal process; pure wrappers are drawn on their parent page only):
   1 system          block design: PS7 (ARM, GP0, HP0..3, FCLK), interconnects, sys_0 with build A / P
   2 sys tops        sys_a_top and sys_p_top: u_xbar slots, IP instances, HP channel bundles
   3 axil_xbar       AXI4-Lite 1 -> N crossbar (REG 1): accept, decode, issue, response paths
   4 IP frame        L3 frame of every IP: axil_slave, <ip>_csr (register file, call state,
                     descriptor check, counters), core, engines; per IP CSR table
   5 axi engines     axi_rd_eng and axi_wr_eng internals
   6 gemv_acc_top    slices (axi_rd_eng + gemv_core), y merge, argmax_red, packer, axi_wr_eng
   7 gemv_core       FSM, x buffer, beat stage, mac_row (dotp), gemv_scale, y FIFO, credit
   8 pim_top         pim_csr, command FIFO, pim_core, engines, packer, command format
   9 pim_core        pim_ctrl, pim_gb, pim_bank x 4, gather mux, gemv_scale, y FIFO
  10 pim_ctrl        FSM (LDW, WRGB, MACAB), word assembly, MAC schedule, gather delay line
  11 pim_bank+gb     bank RAM (144-bit word), MAC, MAC_REG; global buffer (two RAM halves)
  12 attn_top        engines (head sequencer, read port, q assembly, attn_core), KV source
                     (KV_SRC 0 kv_store / KV_SRC 1 kv_rd), KVW path, write arbiter
  13 attn_core       pass FSM (Q, P1, P2, DIV, P3, O), attn_score, exp_unit, udiv_seq, attn_vacc,
                     p / vs buffers, output FIFO
  14 attn leaves     attn_score, exp_unit (+ lut_lerp EXP2N), attn_vacc stage by stage
  15 kv source       kv_store (per kv head RAM, read ports) and kv_rd (DDR command generator)
  16 vec_top         vec_csr, read / write sequencers, axi_rd_eng, vec_core, packer, axi_wr_eng
  17 vec_core        unpacker, shared front buffer, rms_front, swi_front, actq_core, argmax_red
  18 vec fronts      rms_front, swi_front, actq_core phases and datapath
  19 sw executor     fpga/sys/sw: sbench -> lm_h_forward_x -> sx_exec -> drivers -> hal; cache rules

Every name, width, depth and latency is taken from the RTL / SW files named in each page's source
line (commit below). Cycle-level pipelines are in pipeline.drawio (gen/pipe.py).
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', '..', '..', '..', '..', '.claude', 'skills', 'hw-arch-drawio', 'scripts'))
from drawio_arch import Page, write  # noqa: E402

COMMIT = '721e4a9'
LEG_X = 1760


def src(files, extra=''):
    return 'Source: %s @ %s.%s' % (', '.join(files), COMMIT, (' ' + extra) if extra else '')


# ---------------------------------------------------------------------------
# 1 system
# ---------------------------------------------------------------------------
def system():
    p = Page('1 system', 'sys_bd on Zybo Z7-20 (XC7Z020): PS7 + sys_0 (build A: sys_a_top, build P: sys_p_top)',
             src(['fpga/sys/create_project.tcl', 'fpga/sys/src/sys_a_bd.v', 'fpga/sys/src/sys_p_bd.v',
                  'rtl/l4/sys_a_top.sv', 'rtl/l4/sys_p_top.sv', 'docs/spec/system.md 1.2-1.4'],
                 'Block design Tcl prepared, not run (Vivado not used here). INTC default smartconnect. '
                 'One clock FCLK_CLK0 (requested 100 MHz), no interrupt (polling).'))
    ddr = p.box(240, 90, 170, 70, 'DDR3 (PS DDR controller)<br>arena 0x1800_0000 ..', 'mem')
    p.group(20, 200, 410, 640, 'ps7 (processing_system7)', align='left')
    arm = p.box(40, 240, 170, 90, 'ARM Cortex-A9<br>bare-metal system program<br>(fpga/sys/sw)<br>log: UART1 (MIO 48..49)', 'ext')
    gp0 = p.box(40, 380, 170, 60, 'M_AXI_GP0<br>(AXI master, 32 bit)', 'ext')
    hp = p.box(240, 560, 170, 240, 'S_AXI_HP0<br><br>S_AXI_HP1<br><br>S_AXI_HP2<br><br>S_AXI_HP3<br><br>'
               '(64-bit data,<br>enabled per build)', 'ext')
    fclk = p.box(40, 700, 170, 70, 'FCLK_CLK0<br>FCLK_RESET0_N', 'ext')
    icc = p.box(480, 380, 140, 60, 'ic_ctrl<br>(smartconnect 1:1)', 'bus')
    ich = [p.box(480, 565 + 60 * k, 140, 45, 'ic_hp%d (1:1)<br>AXI4 -&gt; AXI3' % k, 'bus') for k in range(4)]
    rst = p.box(480, 870, 140, 60, 'rst_ps7<br>(proc_sys_reset)', 'ext')

    g = p.group(680, 80, 960, 760, 'sys_0 = sys_a_bd.v / sys_p_bd.v (Verilog shell) -&gt; sys_a_top / sys_p_top')
    xb = p.box(720, 160, 170, 110, 'u_xbar<br><b>axil_xbar</b><br>N 4, SLOT_W 4, REG 1<br>slot = addr[15:12]', 'bus')
    hb = p.box(720, 560, 170, 240, 'm00_axi .. m03_axi<br>(m_hp0..3_axi_*)<br><br>AXI4 master<br>data [64], ID [1]<br>'
               'MAX_BURST 16, OUTS 4<br><br>read set (AR, R) and<br>write set (AW, W, B)<br>per HP port', 'bus')
    ga = p.group(940, 115, 680, 210, 'build A: sys_a_top (SLOT_EN 4\'b1101)', align='left')
    a0 = p.box(960, 155, 200, 150, 'slot 0 (0x43C0_0000)<br>u_ga <b>gemv_acc_top</b><br>P 1, NMAX 1024<br><br>HP0: R / W', 'dp')
    a2 = p.box(1185, 155, 200, 150, 'slot 2 (0x43C0_2000)<br>u_at <b>attn_top</b><br>KV_SRC 1 (KV in DDR)<br>'
               'H_PAR 1, HS_MAX 64,<br>TMAX 512<br>HP1: R / W', 'dp')
    a3 = p.box(1410, 155, 190, 150, 'slot 3 (0x43C0_3000)<br>u_ve <b>vec_top</b><br>N_MAX 1024, IDX_W 16<br><br>HP3: R / W', 'dp')
    gpg = p.group(940, 365, 680, 230, 'build P: sys_p_top (SLOT_EN 4\'b1110)', align='left')
    p.box(960, 405, 200, 170, 'slot 1 (0x43C0_1000)<br>u_pi <b>pim_top</b><br>NB 4, LB 16,<br>DEPTH 4096<br><br>HP0: R / W', 'dp')
    p.box(1185, 405, 200, 170, 'slot 2 (0x43C0_2000)<br>u_at <b>attn_top</b><br>KV_SRC 0 (KV in BRAM)<br>'
          'H_PAR 2, HS_MAX 8, TMAX 512,<br>NKV 4, NL 5, KW 12, VW 8<br>HP1: R / W (engine 0)<br>HP2: R (engine 1)', 'dp')
    p.box(1410, 405, 190, 170, 'slot 3 (0x43C0_3000)<br>u_ve <b>vec_top</b><br>N_MAX 1024, IDX_W 16<br><br>HP3: R / W', 'dp')
    p.note(940, 620, 680, 160,
           'Slots (GP0 window 0x43C0_0000, 64 KiB, 4 KiB per slot): 0 gemv_acc "GA" 0x4741_0001, 1 pim "PI" '
           '0x5049_0001, 2 attn "AT" 0x4154_0001, 3 vec "VE" 0x5645_0001 (ID register 0x00). Absent slots and '
           'slots 4..15 read 0 with OKAY, so the program finds the build by reading every ID.<br>'
           'HP ports: A uses HP0, HP1, HP3 (m02_axi unconnected); P uses HP0..HP3 (HP2 read only). Variants: '
           'A2 = gemv_acc P 2 (HP2 R), A\' = attn H_PAR 2, PD = P with KV_SRC 1.<br>'
           'Every buffer an IP reads or writes is inside the arena 0x1800_0000 .. 0x3FF0_0000 (Tcl checks the '
           'DDR segment of every master).')

    p.edge(arm, ddr, 'load / store (L1, L2 cache)', 'data', s='t', t='l', pts=[(125, 125)], both=True)
    p.edge(arm, gp0, 'register access', 'ctrl', s='b', t='t')
    p.edge(gp0, icc, 'M_AXI_GP0', 'data', both=True, lpos=0.55)
    p.edge(icc, xb, 's_axi (AXI4-Lite)<br>addr [16], data [32]', 'data', s='r', t='l', pts=[(660, 410), (660, 215)],
           both=True, lpos=0.3)
    p.edge(xb, ga, '4 KiB slots, addr [12]', 'ctrl', s='r', t='l', sf=0.3, tf=0.5, both=True)
    p.edge(xb, gpg, 'AXI4-Lite x 3', 'ctrl', s='b', t='l', pts=[(805, 480)], both=True)
    p.edge(ga, hb, 'AR/R, AW/W/B [64]', 'data', s='l', t='t', sf=(290 - 115) / 210.0, tf=140 / 170.0,
           pts=[(910, 290), (910, 520), (860, 520)], both=True, lpos=0.0)
    p.edge(gpg, hb, 'AR/R, AW/W/B [64]', 'data', s='l', t='r', sf=(580 - 365) / 230.0, tf=20 / 240.0, both=True,
           lpos=0.0, ldy=12)
    for k in range(4):
        fr = (587 + 60 * k - 560) / 240.0
        p.edge(hb, ich[k], 'm0%d_axi' % k, 'data', s='l', t='r', sf=fr, both=True)
        p.edge(ich[k], hp, 'HP%d' % k, 'data', s='l', t='r', tf=fr, both=True)
    p.edge(hp, ddr, 'HP reads / writes<br>(no ACP, no coherency)', 'data', s='t', t='b', both=True, lpos=0.3)
    p.edge(fclk, rst, 'FCLK_RESET0_N', 'ctrl', s='b', t='l', sf=0.3, pts=[(91, 900)])
    p.edge(fclk, g, 'FCLK_CLK0 -&gt; aclk (clk)', 'ctrl', s='b', t='b', sf=0.8, tf=(1200 - 680) / 960.0,
           pts=[(176, 960), (1200, 960)], lpos=0.3)
    p.edge(rst, g, 'peripheral_aresetn -&gt; aresetn (rst_n)', 'ctrl', s='r', t='b', tf=(1000 - 680) / 960.0,
           pts=[(1000, 900)], lpos=0.0)
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 2 sys tops
# ---------------------------------------------------------------------------
def systops():
    p = Page('2 sys tops', 'sys_a_top (build A) and sys_p_top (build P): instances and wiring only',
             src(['rtl/l4/sys_a_top.sv', 'rtl/l4/sys_p_top.sv', 'docs/spec/system.md 1.7'],
                 'Defaults = build values: S_ADDR_W 16, XB_REG 1, IDW 1, MAX_BURST 16, OUTS 4, FCLK_MHZ 100; IP '
                 'parameters passed through (GA_*, PI_*, AT_*, VE_*), every IP ADDR_W 12. clk, rst_n go to u_xbar and '
                 'all IPs unchanged (no logic in the tops).'))

    def one(x0, title, slots, hps):
        p.group(x0, 80, 780, 650, title)
        xb = p.box(x0 + 30, 300, 160, 140, 'u_xbar<br><b>axil_xbar</b><br>N 4, SLOT_W 4<br>REG = XB_REG<br>'
                   'SLOT_EN %s' % slots[4], 'bus')
        p.port(xb, 's_axi_* (AXI4-Lite)<br>addr [16], data [32]', 'l', 0.5, 'data', length=110)
        ys = [(120, 120), (270, 70), (370, 150), (560, 110)]
        boxes = []
        for k in range(4):
            y, h = ys[k]
            txt, kind = slots[k]
            boxes.append(p.box(x0 + 260, y, 200, h, txt, kind))
        hy = [(135, 90), (370, 70), (455, 80), (570, 90)]
        hpb = []
        for k in range(4):
            y, h = hy[k]
            hpb.append(p.box(x0 + 590, y, 170, h, hps[k], 'bus'))
            p.port(hpb[k], 'm_hp%d_axi_*' % k, 'r', 0.5, 'data', out=True, length=70)
        for k in range(4):
            fy = (ys[k][0] + ys[k][1] / 2.0 - 300) / 140.0
            fy = min(max(fy, 0.08), 0.92)
            kind = 'status' if slots[k][1] == 'ext' else 'ctrl'
            p.edge(xb, boxes[k], 'xb_* [%d]' % k, kind, sf=fy, both=(kind == 'ctrl'), lpos=0.4)
        return boxes, hpb

    sa = [('slot 0: u_ga<br><b>gemv_acc_top</b><br>P = GA_P (1), NMAX 1024,<br>DOT_PIPE 2, SCALE_PIPE 3', 'dp'),
          ('slot 1: absent (pim)<br>xb_* [1] inputs tied 0', 'ext'),
          ('slot 2: u_at<br><b>attn_top</b><br>H_PAR 1, KV_SRC 1 (DDR),<br>HS_MAX 64, TMAX 512,<br>CH 16', 'dp'),
          ('slot 3: u_ve<br><b>vec_top</b><br>N_MAX 1024, IDX_W 16,<br>LUT_PIPE 2, Q_DEPTH 8', 'dp'),
          "4'b1101"]
    ha = ['m_hp0_axi_*<br>R: u_ga slice 0<br>W: u_ga (y)', 'm_hp1_axi_*<br>R: u_at engine 0<br>W: u_at (p, o)',
          'm_hp2_axi_*: tied off<br>(VALID 0, READY 1)<br>A2: R u_ga slice 1<br>A\': R u_at engine 1',
          'm_hp3_axi_*<br>R: u_ve<br>W: u_ve']
    x0 = 100
    b, h = one(x0, 'sys_a_top (build A)', sa, ha)
    p.edge(b[0], h[0], 'AR/R, AW/W/B [64]', 'data', both=True)
    p.edge(b[2], h[1], 'AR/R, AW/W/B [64]', 'data', sf=35 / 150.0, both=True)
    p.edge(b[3], h[3], 'AR/R, AW/W/B [64]', 'data', sf=55 / 110.0, both=True)
    p.edge(b[0], h[2], 'AR/R (GA_P 2)', 'status', sf=0.8, tf=0.75, pts=[(x0 + 525, 216), (x0 + 525, 515)], lpos=0.3)
    sp = [('slot 0: absent (gemv_acc)<br>xb_* [0] inputs tied 0', 'ext'),
          ('slot 1: u_pi <b>pim_top</b><br>NB 4, LB 16, DEPTH 4096', 'dp'),
          ('slot 2: u_at<br><b>attn_top</b><br>H_PAR 2, KV_SRC 0 (BRAM),<br>HS_MAX 8, TMAX 512,<br>NKV 4, NL 5, KW 12, VW 8', 'dp'),
          ('slot 3: u_ve<br><b>vec_top</b><br>N_MAX 1024, IDX_W 16,<br>LUT_PIPE 2, Q_DEPTH 8', 'dp'),
          "4'b1110"]
    hpp = ['m_hp0_axi_*<br>R: u_pi (LDW, WRGB)<br>W: u_pi (y)', 'm_hp1_axi_*<br>R: u_at engine 0<br>W: u_at (p, o)',
           'm_hp2_axi_*<br>R: u_at engine 1<br>W: tied off', 'm_hp3_axi_*<br>R: u_ve<br>W: u_ve']
    x0 = 960
    b, h = one(x0, 'sys_p_top (build P)', sp, hpp)
    p.edge(b[1], h[0], 'AR/R, AW/W/B [64]', 'data', pts=[(x0 + 525, 305), (x0 + 525, 180)], both=True, lpos=0.6)
    p.edge(b[2], h[1], 'AR/R, AW/W/B [64]', 'data', sf=35 / 150.0, both=True)
    p.edge(b[2], h[2], 'AR/R [64] eng. 1', 'data', sf=125 / 150.0, both=True)
    p.edge(b[3], h[3], 'AR/R, AW/W/B [64]', 'data', sf=55 / 110.0, both=True)
    p.note(100, 760, 1640, 70,
           'Port names: s_axi_&lt;ch&gt;_&lt;i|o&gt; (AXI4-Lite, S_ADDR_W bits), m_hp&lt;k&gt;_axi_&lt;ch&gt;_&lt;i|o&gt; (k = 0..3, '
           'AXI4 master, 64-bit data, IDW-bit IDs). Both tops have the same port list (one block design shell). An unused '
           'channel set is tied off: VALID 0, RREADY / BREADY 1, other outputs 0. Elaboration checks: sys_a_top GA_P and '
           'AT_H_PAR 1 or 2, not both 2 (HP2 read twice); sys_p_top AT_H_PAR 1 or 2 (1: HP2 tied off).')
    p.legend(1830, 90)
    return p


# ---------------------------------------------------------------------------
# 3 axil_xbar
# ---------------------------------------------------------------------------
def xbar():
    p = Page('3 axil_xbar', 'axil_xbar: AXI4-Lite 1 -&gt; N crossbar (internal, REG = 1)',
             src(['rtl/l4/axil_xbar.sv'], 'Build parameters N 4, SLOT_W 4, S_ADDR_W 16, SLOT_EN A 4\'b1101 / P 4\'b1110. '
                 'Control registers (accept, valid, ready) reset; address, data, PROT, WSTRB, slot index load at a '
                 'handshake.'))
    p.group(260, 80, 1180, 650, 'axil_xbar')
    aw = p.box(320, 120, 230, 90, 'AW accept (1 outstanding)<br>aw_acc_q, awaddr_q [12], awprot_q<br>'
               'slot decode -&gt; aw_hit_q, wsel_q', 'bus')
    w = p.box(320, 250, 230, 80, 'W accept<br>w_acc_q, wdata_q [32],<br>wstrb_q [4]', 'bus')
    wi = p.box(960, 120, 230, 110, 'write issue (LAT_REQ 1)<br>m_awvalid_q [N], m_wvalid_q [N]<br>w_iss_q (W after the slot<br>'
               'is known)', 'bus')
    br = p.box(640, 360, 230, 90, 'B return (LAT_RSP 1)<br>bvalid_q, bresp_q [2], m_bready_q [N]<br>'
               'absent slot: OKAY, no slave', 'bus')
    ar = p.box(320, 480, 230, 90, 'AR accept (1 outstanding)<br>ar_acc_q, araddr_q [12], arprot_q<br>'
               'slot decode -&gt; rsel_q', 'bus')
    ri = p.box(960, 480, 230, 90, 'read issue (LAT_REQ 1)<br>m_arvalid_q [N]', 'bus')
    rr = p.box(640, 610, 230, 100, 'R return (LAT_RSP 1)<br>rvalid_q, rdata_q [32], rresp_q [2]<br>m_rready_q [N]<br>'
               'absent slot: rdata 0, OKAY', 'bus')
    p.port(aw, 's_axi_aw*_i [16]', 'l', 0.35, 'data', length=200)
    p.port(aw, 's_axi_awready_o', 'l', 0.75, 'ctrl', out=True, length=200)
    p.port(w, 's_axi_wdata_i [32], s_axi_wstrb_i', 'l', 0.35, 'data', length=200)
    p.port(w, 's_axi_wready_o', 'l', 0.75, 'ctrl', out=True, length=200)
    p.port(ar, 's_axi_ar*_i [16]', 'l', 0.35, 'data', length=200)
    p.port(ar, 's_axi_arready_o', 'l', 0.75, 'ctrl', out=True, length=200)
    p.port(br, 's_axi_bresp_o [2], s_axi_bvalid_o', 'l', 0.5, 'ctrl', out=True, length=520)
    p.port(rr, 's_axi_rdata_o [32], s_axi_rresp_o, s_axi_rvalid_o', 'l', 0.5, 'data', out=True, length=520)
    p.port(wi, 'm_axi_aw*_o [N][12], m_axi_w*_o [N][32]', 'r', 0.3, 'data', out=True, length=300)
    p.port(wi, 'm_axi_awready_i, m_axi_wready_i [N]', 'r', 0.75, 'ctrl', length=300)
    p.port(br, 'm_axi_bresp_i [N][2], m_axi_bvalid_i [N]', 'r', 0.5, 'ctrl', length=570)
    p.port(ri, 'm_axi_ar*_o [N][12]', 'r', 0.3, 'ctrl', out=True, length=300)
    p.port(ri, 'm_axi_arready_i [N]', 'r', 0.75, 'ctrl', length=300)
    p.port(rr, 'm_axi_rdata_i [N][32], m_axi_rresp_i, m_axi_rvalid_i', 'r', 0.5, 'data', length=570)
    p.edge(aw, wi, 'awaddr_q, awprot_q, aw_hit_q, wsel_q', 'ctrl', sf=0.3, tf=0.25)
    p.edge(w, wi, 'wdata_q, wstrb_q', 'data', sf=0.5, tf=0.75, pts=[(900, 290), (900, 202)])
    p.edge(ar, ri, 'araddr_q, arprot_q, rsel_q', 'ctrl')
    p.note(260, 750, 1180, 80,
           'Write path (AW, W, B) and read path (AR, R) are independent, each with 1 transaction outstanding: the next AW / W '
           '(AR) is accepted after the master-side B (R) handshake. REG 1: slave AWVALID = AW hs + 1, WVALID = max(AW, W hs) + 1, '
           'ARVALID = AR hs + 1, master BVALID / RVALID = slave hs + 1. Measured (tb, slave ready at once): read and write 3 cycles '
           'request hs -&gt; response VALID. REG 0 = combinational pass-through (LAT_REQ = LAT_RSP = 0). Slot decode (both '
           'paths): slot = addr[12 +: SLOT_W] = addr[15:12], present if slot &lt; N, SLOT_EN[slot] = 1 and '
           'addr[S_ADDR_W-1:12+SLOT_W] = 0; the slave gets addr[11:0].')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 4 IP frame (axil_slave + <ip>_csr)
# ---------------------------------------------------------------------------
def frame():
    p = Page('4 IP frame', 'L3 IP frame (gemv_acc_top, pim_top, attn_top, vec_top): axil_slave + &lt;ip&gt;_csr + core + engines',
             src(['rtl/l1/axil_slave.sv', 'rtl/l3/gemv_acc_csr.sv', 'rtl/l3/pim_csr.sv', 'rtl/l3/attn_csr.sv',
                  'rtl/l3/vec_csr.sv', 'docs/spec/arch.md 7.2'],
                 'axil_slave copied unchanged from pqc-ntt-ip. ADDR_W 12 (4 KiB slot), DATA_W 32.'))
    g = p.group(20, 80, 1700, 560, 'L3 IP top (u_axil, u_csr, IP-specific core and control, u_rd / u_wr)', align='left')
    ax = p.box(120, 170, 190, 240, 'u_axil<br><b>axil_slave</b><br><br>AW / W / AR 1-entry buffers,<br>B / R response regs<br><br>'
               'AW+W or AR hs c<br>-&gt; strobe c + 1<br>-&gt; BVALID / RVALID c + 2', 'bus')
    p.port(ax, 's_axi_* (AXI4-Lite)<br>addr [12], data [32]', 'l', 0.5, 'data', length=160)
    cg = p.group(400, 120, 640, 480, 'u_csr: &lt;ip&gt;_csr', align='left')
    rf = p.box(430, 160, 200, 120, 'register file<br>0x00 ID, 0x04 CONFIG<br>0x40.. descriptor (RW)<br>'
               'read mux (others read 0,<br>WSTRB ignored)', 'bus')
    cs = p.box(720, 160, 290, 120, 'call state<br>CTRL write s: accept if idle<br>check s+1 .. v (v = s + CHK_CYC)<br>'
               'v: start_o, or BAD_DESC / MISALIGN<br>busy v+1 .. done_i cycle e', 'ctrl')
    ck = p.box(430, 340, 200, 110, 'descriptor check<br>ranges, 8 B alignment,<br>no wrap past 2^32<br>'
               'umul_seq / udiv_seq<br>(sequential, no runtime mult.)', 'dp')
    cn = p.box(720, 340, 290, 110, 'counters (last call)<br>CYCLES = e - s (check included)<br>RD_STALL, WR_STALL (events)<br>'
               'OPS (completed)', 'ctrl')
    er = p.box(720, 490, 290, 90, 'STATUS: busy, done_sticky, err_any<br>ERR (W1C, set wins over clear):<br>'
               'START_BUSY, BAD_OP, BAD_DESC, MISALIGN, ...', 'ctrl')
    core = p.box(1140, 170, 230, 230, 'IP core + top control<br>(gemv_core slices / pim_core /<br>attn_core engines / vec_core,<br>'
                 'command sequencers,<br>packer, merge)<br><br>pages 6 .. 18', 'dp')
    rd = p.box(1470, 170, 200, 90, 'u_rd: <b>axi_rd_eng</b><br>(attn: one per engine,<br>gemv_acc: one per slice)', 'bus')
    wr = p.box(1470, 330, 200, 80, 'u_wr: <b>axi_wr_eng</b><br>(one per IP)', 'bus')
    p.port(rd, 'm_axi_ar* / r* [64]', 't', 0.5, 'data', out=True, length=60)
    p.port(wr, 'm_axi_aw* / w* / b* [64]', 'b', 0.5, 'data', out=True, length=70)
    for i, (lab, kind, fwd) in enumerate([('wr_en, wr_addr [12]', 'ctrl', 1), ('wr_data [32]', 'data', 1),
                                         ('rd_en, rd_addr [12]', 'ctrl', 1), ('rd_data [32]', 'data', 0)]):
        y = 175 + 30 * i
        if fwd:
            p.edge(ax, rf, lab, kind, sf=(y - 170) / 240.0, tf=(y - 160) / 120.0)
        else:
            p.edge(rf, ax, lab, kind, s='l', t='r', sf=(y - 160) / 120.0, tf=(y - 170) / 240.0)
    p.edge(rf, cs, 'CTRL write (start, op)', 'ctrl', sf=0.3, tf=0.3)
    p.edge(rf, ck, 'descriptor', 'data', s='b', t='t')
    p.edge(ck, cs, 'verdict at v', 'status', s='r', t='b', sf=0.05, tf=25 / 290.0, pts=[(690, 345), (690, 305), (745, 305)],
           lpos=-0.6)
    p.edge(cs, core, 'start_o, op_* (latched descriptor)', 'ctrl', s='r', t='l', sf=0.4, tf=0.15, lpos=0.0)
    p.edge(core, cn, 'done_i, rd_stall_i, wr_stall_i,<br>rd_err_i, wr_err_i', 'status', s='l', t='r', sf=0.75, tf=0.4,
           pts=[(1075, 342), (1075, 384)], lpos=0.6)
    p.edge(cn, er, 'err events', 'status', s='b', t='t')
    p.edge(core, rd, 'cmd (addr, bytes)', 'ctrl', s='r', t='l', sf=0.1, tf=0.25)
    p.edge(rd, core, 'd_data [64], d_last', 'data', s='l', t='r', sf=0.75, tf=0.33)
    p.edge(core, wr, 'cmd + in_data [64]', 'data', s='r', t='l', sf=0.8, tf=0.5, pts=[(1420, 354), (1420, 370)])
    p.note(20, 660, 1700, 130,
           '<b>Per IP CSR</b> (32-bit registers, common frame 0x00 ID .. 0x20 OPS):<br>'
           'gemv_acc_csr: ID 0x4741_0001, op 1 GEMV, CHK_CYC = NBW + 1 = 9 (umul_seq u_wmul ROWS x (1 + ceil(N/8))), descriptor 0x40 W_ADDR .. 0x5C FLAGS, '
           '0x60 ARGMAX_IDX, 0x64 ARGMAX_VAL; ERR bits START_BUSY, BAD_OP, BAD_DESC, MISALIGN, RD_RESP, WR_RESP.<br>'
           'pim_csr: ID 0x5049_0001, op 1 RUN / 2 FLUSH, CMD0..CMD3 (0x40..0x4C) + CMD_PUSH 0x50 checked in PCHK_CYC = 9 (umul_seq u_bmul, u_lmul) '
           'then pushed to the command FIFO; STATUS [23:8] FIFO level, bit3 push_busy; ST_WRGB / ST_MAC / ST_RDMAC 0x60..0x68.<br>'
           'attn_csr: ID 0x4154_0001, op 1 ATTN / 2 KVW, CHK_CYC 10 (KV_SRC 0) / 18 (KV_SRC 1) with umul_seq u_mq, u_mp, u_mw, u_m0, u_mr, '
           'u_msh, u_mth, u_mks, u_mkh and udiv_seq u_div; products seqhs_o, ths_o, kw0_o go to the top.<br>'
           'vec_csr: ID 0x5645_0001, op 1 RMSNORM / 2 SWIGLU / 3 ACTQ / 4 ARGMAX, 1-cycle check (shifts and adds only, v = s + 1); '
           '0x24 ARGMAX_IDX, 0x28 ARGMAX_VAL.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 5 axi engines
# ---------------------------------------------------------------------------
def engines():
    p = Page('5 axi engines', 'axi_rd_eng and axi_wr_eng: AXI4 burst masters (internal)',
             src(['rtl/l1/axi_rd_eng.sv', 'rtl/l1/axi_wr_eng.sv', 'docs/spec/hierarchy.md 3.6'],
                 'DW 64 (fixed), AW 32, IDW 1, LEN_W 32, MAX_BURST 16, OUTS 4; RD_FIFO = MAX_BURST x OUTS = 64, '
                 'WR_FIFO = 2 x MAX_BURST = 32 (IP defaults). INCR, SIZE 8 B, ID 0, AXCACHE 4\'b0011.'))
    p.group(240, 80, 1300, 330, 'axi_rd_eng')
    c = p.box(290, 140, 200, 100, 'command<br>act_q (owns a command)<br>reject: addr[2:0] != 0,<br>bytes 0, wrap past 2^AW', 'ctrl')
    bs = p.box(570, 140, 200, 100, 'burst split<br>blen = min(beats left,<br>cfg_burst_i, beats to 4 KiB)', 'ctrl')
    ari = p.box(850, 140, 230, 100, 'AR issue<br>ar_go = act_q &amp;&amp; outs_q &lt; olim<br>&amp;&amp; space_q &gt;= blen<br>arvalid_q', 'bus')
    bi = p.box(850, 290, 230, 90, 'u_binfo<br>sync_fifo OUTS x 9<br>(burst info, RLAST check)', 'mem')
    rb = p.box(1170, 230, 220, 110, 'u_rbuf<br>sync_fifo FIFO_DEPTH x 65<br>{last, data [64]}<br>RREADY = not full', 'mem')
    p.port(c, 'cmd_valid_i, cmd_addr_i [32],<br>cmd_bytes_i [32], cmd_ready_o', 'l', 0.5, 'ctrl', length=230)
    p.port(ari, 'm_axi_ar*_o', 't', 0.5, 'ctrl', out=True, length=40)
    p.port(rb, 'm_axi_rdata_i [64], m_axi_rlast_i,<br>m_axi_rresp_i, m_axi_rvalid_i', 't', 0.5, 'data', length=110)
    p.port(rb, 'd_valid_o, d_data_o [64],<br>d_last_o, d_ready_i', 'r', 0.5, 'data', out=True, length=150)
    p.edge(c, bs, 'addr, beats left', 'ctrl')
    p.edge(bs, ari, 'blen', 'ctrl')
    p.edge(ari, bi, 'push at AR', 'ctrl', s='b', t='t')
    p.edge(bi, rb, 'burst length', 'status', s='r', t='l', tf=0.8)
    p.edge(rb, ari, 'space_q += d_hs', 'status', s='l', t='r', sf=0.2, tf=0.75, pts=[(1125, 252), (1125, 215)], lpos=0.5)

    p.group(240, 470, 1300, 380, 'axi_wr_eng')
    wc = p.box(290, 530, 200, 90, 'command<br>act_q, addr, beats left<br>(same reject rule)', 'ctrl')
    wb = p.box(290, 690, 200, 90, 'u_wbuf<br>sync_fifo FIFO_DEPTH x 64', 'mem')
    un = p.box(570, 690, 200, 90, 'unc_q<br>buffered beats not yet<br>given to an AW', 'ctrl')
    awi = p.box(570, 530, 230, 90, 'AW issue<br>aw_go = act_q &amp;&amp; outs_q &lt; olim<br>&amp;&amp; unc_q &gt;= blen', 'bus')
    wq = p.box(880, 530, 200, 90, 'u_wq<br>sync_fifo OUTS x 16<br>{wq_len, wq_strb}', 'mem')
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
           'Status (both): busy_o, done_o (read: last beat handshake; write: B of the last burst; or the reject cycle), '
           'stall_o (read: busy &amp;&amp; d_ready &amp;&amp; !d_valid; write: in_valid_i &amp;&amp; !in_ready_o), err_resp_o (RRESP / BRESP bit 1, sticky), '
           'err_cmd_o, err_clr_i; done_o of the write engine = B of the last burst (u_bq). Read: AR only if the buffer can take the whole burst, so R never stalls. Write: AW only when '
           'the whole burst is buffered (store-and-forward), W follows its AW without gaps. Measured (Questa, latency 1): '
           '1 beat / cycle with burst 16 x outstanding &gt;= 2.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 6 gemv_acc_top
# ---------------------------------------------------------------------------
def gemv_acc_top():
    p = Page('6 gemv_acc_top', 'gemv_acc_top: GEMV accelerator IP (internal)',
             src(['rtl/l3/gemv_acc_top.sv', 'docs/spec/gemv_acc.md'],
                 'Build A: P 1, MAX_BURST 16, OUTS 4, RD_FIFO 64, WR_FIFO 32, NMAX 1024, ROWS_W 16, IDX_W 16, DOT_PIPE 2, '
                 'SCALE_PIPE 3, Y_DEPTH 16. y[r] = sat32(rshr(dot8(W[r], x) wm[r] xm, we + xe - fo)).'))
    p.group(20, 80, 1700, 560, 'gemv_acc_top', align='left')
    ax = p.box(60, 150, 150, 90, 'u_axil<br><b>axil_slave</b>', 'bus')
    cs = p.box(60, 300, 150, 200, 'u_csr<br><b>gemv_acc_csr</b><br><br>descriptor latch,<br>check s+1 .. v<br>(CHK_CYC 9,<br>umul_seq u_wmul)<br>'
               'CYCLES, RD_STALL,<br>WR_STALL, OPS', 'bus')
    p.port(ax, 's_axi_* [12] / [32]', 'l', 0.5, 'data', length=60)
    p.group(260, 110, 760, 330, 'g_slice[p], p &lt; P (P 2: slice p computes rows r mod 2 = p)', align='left')
    sq = p.box(290, 160, 190, 110, 'command sequencer<br>xpend_q: x cmd (X_ADDR, N B)<br>wleft_q, wa_q: row records<br>'
               'P 1: one cmd, ROWS x RB B<br>P 2: one cmd per row, RB B', 'ctrl')
    rd = p.box(600, 160, 160, 100, 'u_rd<br><b>axi_rd_eng</b><br>(HP port p, read only)', 'bus')
    rt = p.box(600, 320, 160, 90, 'read stream router<br>xph_q: x port until the<br>last beat of the x cmd', 'ctrl')
    co = p.box(870, 190, 170, 210, 'u_core<br><b>gemv_core</b><br><br>LANES 8, NMAX 1024<br>DOT_PIPE 2,<br>SCALE_PIPE 3,<br>'
               'Y_DEPTH 16<br>(page 7)', 'dp')
    mg = p.box(1110, 190, 160, 90, 'y merge<br>sel_q, yrow_q<br>row r from slice r mod P', 'ctrl')
    am = p.box(1110, 360, 160, 80, 'u_am <b>argmax_red</b><br>IDX_W 16<br>(first maximum)', 'dp')
    pk = p.box(1330, 190, 170, 90, 'packer<br>half_q, lo_q, pk_data_q<br>y[2k] in [31:0]', 'dp')
    wr = p.box(1550, 190, 150, 90, 'u_wr<br><b>axi_wr_eng</b><br>(port 0)', 'bus')
    dn = p.box(1330, 380, 230, 100, 'completion<br>all_done = busy<br>&amp;&amp; every core_fin_now<br>&amp;&amp; (wr_fin_q || wr_done)<br>'
               '&amp;&amp; (am_fin_q || am_done)', 'ctrl')
    p.port(rd, 'm_axi_ar* / r* [P][64]', 't', 0.5, 'data', out=True, length=70)
    p.port(wr, 'm_axi_aw* / w* / b* [64]', 't', 0.5, 'data', out=True, length=70)
    p.edge(ax, cs, 'wr_en, wr_addr, wr_data,<br>rd_en, rd_addr / rd_data', 'ctrl', s='b', t='t', both=True)
    p.edge(cs, sq, 'start (v), x_addr, w_addr,<br>n, rows, wbytes', 'ctrl', s='r', t='l', sf=0.1, tf=0.5, pts=[(240, 320), (240, 215)])
    p.edge(cs, co, 'start_q (v + 1), rows_p, n,<br>xm [17], we, xe, fo [8]', 'ctrl', s='r', t='b', sf=0.8, tf=0.5,
           pts=[(955, 460)], lpos=-0.5)
    p.edge(sq, rd, 'cmd_valid, cmd_addr [32],<br>cmd_bytes [32]', 'ctrl')
    p.edge(rd, rt, 'd_data [64], d_last', 'data', s='b', t='t')
    p.edge(rt, co, 'x_valid, x_data_i [64]', 'data', s='r', t='l', sf=0.25, tf=(342 - 190) / 210.0)
    p.edge(rt, co, 'w_valid, w_data_i [64]', 'data', s='r', t='l', sf=0.75, tf=(387 - 190) / 210.0)
    p.edge(co, mg, 'y_valid, y_data [32]', 'data', s='r', t='l', sf=(235 - 190) / 210.0)
    p.edge(mg, pk, 'm_data [32] (y_en)', 'data')
    p.edge(mg, am, 'm_data, first, last<br>(argmax_en)', 'data', s='b', t='t')
    p.edge(pk, wr, 'pk_data_q [64]', 'data')
    p.edge(co, dn, 'core_done', 'status', s='b', t='l', sf=0.8, tf=0.75, pts=[(1006, 455)])
    p.edge(wr, dn, 'wr_done, stall_o', 'status', s='b', t='t', tf=0.75, pts=[(1625, 330), (1502, 330)])
    p.edge(am, cs, 'am_done, am_idx [16], am_max [32]', 'status', s='b', t='b', sf=0.5, tf=0.7,
           pts=[(1190, 540), (165, 540)], lpos=0.4)
    p.edge(dn, cs, 'done_i (all_done), rd/wr_stall_ev, rd/wr_err_ev', 'status', s='b', t='b', sf=0.5, tf=0.3,
           pts=[(1445, 580), (105, 580)], lpos=0.3)
    p.note(20, 660, 1700, 120,
           'Call: CTRL write s, check s+1 .. v (v = s + 9), cores start and sequencers load in v + 1, commands from v + 2; end e when every '
           'started core is done, the y write has its last B (y_en) and argmax_red is done (argmax_en). CYCLES = e - s. Row record RB = 8 (1 + ceil(N/8)) '
           'bytes: header beat (wm in [15:0]) + weight beats. RD_STALL: a core ready for a read beat without one; WR_STALL: axi_wr_eng stall_o.<br>'
           'Measured (Questa, memory model latency 1, no stall, P 1; docs/spec/gemv_acc.md 5): 15M classifier 32000 x 288 with y_en and argmax_en '
           'CYCLES 1,184,069 .. 1,184,077; 260K token (36 calls) 37,903 .. 37,938; closed form y_en 0: nb + ROWS (1 + nb) + 15 + Xd + 9.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 7 gemv_core
# ---------------------------------------------------------------------------
def gemv_core():
    p = Page('7 gemv_core', 'gemv_core: one GEMV slice (internal)',
             src(['rtl/l2/gemv_core.sv', 'rtl/l1/mac_row.sv', 'rtl/l0/dotp.sv', 'rtl/l1/gemv_scale.sv'],
                 'LANES 8, NMAX 1024 (XD = 128 words, ACC_W = 15 + log2 NMAX = 25), ROWS_W 16, DOT_PIPE 2, SCALE_PIPE 3, '
                 'Y_DEPTH 16. L_PIPE = 4 + DOT_PIPE + SCALE_PIPE = 9.'))
    p.group(200, 90, 1440, 590, 'gemv_core')
    fsm = p.box(260, 150, 230, 110, 'state_q<br>S_IDLE -&gt; S_LOADX (x beats)<br>-&gt; S_RUN (row records)<br>'
                '-&gt; S_WAIT (last y) -&gt; done_q', 'ctrl')
    cn = p.box(560, 150, 260, 110, 'counters<br>xcnt_q, bidx_q (0 = header),<br>rcnt_q, ycnt_q<br>cred_q: rows header -&gt; y &lt; Y_DEPTH', 'ctrl')
    cf = p.box(890, 150, 260, 110, 'cfg regs (at start_i)<br>rows_q, nb_q = ceil(n/8), lmask_q<br>xm_q [17]<br>'
               'sh_q = we + xe - fo [10]', 'dp')
    xm = p.box(260, 330, 170, 80, 'x lane mask<br>last beat: lanes &gt;= n -&gt; 0', 'dp')
    xb = p.box(500, 320, 170, 100, 'u_xbuf <b>ram_sdp</b><br>128 x 64 (NMAX/8)<br>RD_LAT 1', 'mem')
    ws = p.box(500, 480, 170, 120, 'beat stage<br>wm_q = header [15:0]<br>ws_data_q [64],<br>ws_first_q, ws_last_q,<br>ws_wm_q [16]', 'dp')
    mc = p.box(780, 360, 190, 150, 'u_mac <b>mac_row</b><br>u_dotp: 8 x int8 x int8<br>+ adder tree (PIPE 2)<br>'
               'acc_q [25] = first ? sum<br>: acc_q + sum<br>LATENCY 3', 'dp')
    wd = p.box(780, 560, 190, 70, 'wm_dl [LAT_M = 3]<br>(wm aligned with acc)', 'dp')
    sc = p.box(1080, 380, 200, 140, 'u_scale <b>gemv_scale</b><br>S = acc x wm [41]<br>P = S x xm [58]<br>'
               'rshr_sat(P, sh) -&gt; sat32<br>PIPE 3 (LATENCY 3)', 'dp')
    yf = p.box(1360, 400, 160, 100, 'u_yfifo<br><b>sync_fifo</b><br>16 x 32', 'mem')
    p.port(xm, 'x_valid_i, x_data_i [64]', 'l', 0.35, 'data', length=200)
    p.port(fsm, 'x_ready_o (S_LOADX)', 'l', 0.4, 'ctrl', out=True, length=200)
    p.port(ws, 'w_valid_i, w_data_i [64]', 'l', 0.35, 'data', length=440)
    p.port(fsm, 'w_ready_o (S_RUN &amp;&amp; credit)', 'l', 0.75, 'ctrl', out=True, length=200)
    p.port(cf, 'start_i, rows_i [16], n_i [11],<br>we_i, xe_i, fo_i [8], xm_i [17]', 't', 0.5, 'ctrl', length=40)
    p.port(fsm, 'busy_o, done_o', 't', 0.5, 'status', out=True, length=40)
    p.port(yf, 'y_valid_o, y_data_o [32]', 'r', 0.35, 'data', out=True, length=200)
    p.port(yf, 'y_ready_i', 'r', 0.75, 'ctrl', length=200)
    p.edge(fsm, cn, 'state', 'ctrl', both=True)
    p.edge(cf, cn, 'nb_q, rows_q', 'ctrl', s='l', t='r')
    p.edge(xm, xb, 'x_wdata [64]', 'data', s='r', t='l', sf=0.5, tf=0.5)
    p.edge(cn, xb, 'we = x_hs, waddr = xcnt_q;<br>re = wbeat_hs, raddr = bidx_q - 1', 'ctrl', s='b', t='t', sf=0.2, tf=0.6,
           pts=[(612, 290)], lpos=0.0)
    p.edge(xb, mc, 'x_rdata [64] (b_i)', 'data', s='r', t='l', sf=0.6, tf=0.25)
    p.edge(ws, mc, 'ws_data_q [64] (a_i),<br>first, last, valid', 'data', s='r', t='l', sf=0.3, tf=0.75)
    p.edge(ws, wd, 'ws_wm_q [16]', 'data', s='r', t='l', sf=0.85, tf=0.5)
    p.edge(mc, sc, 'acc [25], acc_valid', 'data', s='r', t='l', sf=0.4, tf=0.3)
    p.edge(wd, sc, 'wm_dl[2] [16]', 'data', s='r', t='b', tf=0.5)
    p.edge(cf, sc, 'xm_q [17], sh_q [10]', 'ctrl', s='b', t='t', sf=0.6, tf=0.5, pts=[(1046, 300), (1180, 300)])
    p.edge(sc, yf, 'sy [32], sv', 'data', sf=0.4, tf=0.4)
    p.edge(yf, cn, 'y_hs', 'status', s='t', t='r', sf=0.5, tf=0.85, pts=[(1440, 293), (850, 293)], lpos=-0.6)
    p.note(200, 700, 1440, 90,
           'One w beat per cycle in S_RUN (header beat, then ceil(n/8) weight beats per row). No backpressure inside the pipeline: a row header is '
           'accepted only while cred_q &lt; Y_DEPTH (rows between header and y acceptance), so the y FIFO cannot overflow '
           '(sim check L2_OVF). Cycles with every beat available: C = ceil(n/8) + rows (1 + ceil(n/8)) + L_PIPE, L_PIPE 9 '
           '(x buffer read 1 + mac_row 3 + gemv_scale 3 + FIFO 1 + done 1), measured in the gemv_core TB (hierarchy.md 3.5).')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 8 pim_top
# ---------------------------------------------------------------------------
def pim_top():
    p = Page('8 pim_top', 'pim_top: GEMV PIM IP (internal)',
             src(['rtl/l3/pim_top.sv', 'rtl/l3/pim_csr.sv', 'docs/spec/pim.md'],
                 'Build P: NB 4, LB 16, DEPTH 4096, NMAX 1024, CMD_DEPTH 32, DOT_PIPE 2, SCALE_PIPE 3, Y_DEPTH 32, '
                 'MAX_BURST 16, OUTS 4. One HP port (read + write channels).'))
    p.group(20, 80, 1700, 540, 'pim_top', align='left')
    ax = p.box(60, 150, 150, 90, 'u_axil<br><b>axil_slave</b>', 'bus')
    cs = p.box(60, 300, 170, 230, 'u_csr<br><b>pim_csr</b><br><br>CMD0..CMD3, CMD_PUSH<br>push check PCHK_CYC 9<br>'
               '(umul_seq u_bmul, u_lmul):<br>BAD_CMD, BAD_DESC,<br>MISALIGN, FIFO_OVF,<br>PUSH_BUSY<br>CTRL op 1 RUN, 2 FLUSH', 'bus')
    p.port(ax, 's_axi_* [12] / [32]', 'l', 0.5, 'data', length=60)
    cf = p.box(330, 320, 170, 100, 'u_cfifo<br><b>sync_fifo</b><br>32 x 128 (commands)', 'mem')
    rc = p.box(330, 150, 200, 110, 'run control<br>core_cmd_valid = fifo_valid<br>&amp;&amp; busy &amp;&amp; !run_flush<br>'
               'fifo_ready = busy &amp;&amp;<br>(run_flush || core_cmd_ready)', 'ctrl')
    co = p.box(640, 240, 220, 250, 'u_core<br><b>pim_core</b><br><br>pim_ctrl, pim_gb,<br>pim_bank x 4,<br>gather mux,<br>'
               'gemv_scale, y FIFO<br>(pages 9 .. 11)', 'dp')
    rd = p.box(960, 150, 180, 90, 'u_rd<br><b>axi_rd_eng</b><br>(LDW row records, WRGB x)', 'bus')
    pk = p.box(960, 330, 180, 90, 'packer<br>half_q, lo_q, pk_data_q<br>y[2k] in [31:0]', 'dp')
    wr = p.box(1220, 330, 170, 90, 'u_wr<br><b>axi_wr_eng</b><br>(y)', 'bus')
    dn = p.box(1220, 470, 260, 100, 'run end<br>run_done = busy &amp;&amp; !push_busy<br>&amp;&amp; fifo_level == 0 &amp;&amp;<br>'
               '(run_flush || (!core_busy &amp;&amp; !wr_busy))', 'ctrl')
    p.port(rd, 'm_axi_ar* / r* [64]', 't', 0.5, 'data', out=True, length=60)
    p.port(wr, 'm_axi_aw* / w* / b* [64]', 'r', 0.5, 'data', out=True, length=120)
    p.edge(ax, cs, 'register strobes / rd_data', 'ctrl', s='b', t='t', both=True)
    p.edge(cs, cf, 'push, push_data [128]', 'data', sf=(355 - 300) / 230.0, tf=0.35)
    p.edge(cf, cs, 'fifo_level, fifo_in_ready', 'status', s='l', t='r', sf=0.75, tf=(395 - 300) / 230.0)
    p.edge(cs, rc, 'start, busy, run_flush', 'ctrl', s='r', t='l', sf=0.05, tf=0.5, pts=[(280, 311), (280, 205)])
    p.edge(cf, co, 'fifo_data [128] (fields)', 'data', s='r', t='l', sf=0.4, tf=(360 - 240) / 250.0)
    p.edge(rc, co, 'cmd_valid / cmd_ready', 'ctrl', s='r', t='l', sf=0.5, tf=(265 - 240) / 250.0, pts=[(600, 205), (600, 265)])
    p.edge(co, rd, 'rd_cmd (addr, bytes)', 'ctrl', s='r', t='l', sf=(170 - 240) / 250.0 if False else 0.08, tf=0.6,
           pts=[(910, 260), (910, 204)])
    p.edge(rd, co, 'd_data [64]', 'data', s='b', t='r', sf=0.3, tf=(300 - 240) / 250.0, pts=[(1014, 300)])
    p.edge(co, pk, 'y_valid, y_data [32], y_last', 'data', s='r', t='l', sf=(375 - 240) / 250.0, tf=0.5)
    p.edge(co, wr, 'wr_cmd (addr, 4 rows B)', 'ctrl', s='r', t='b', sf=(450 - 240) / 250.0, tf=0.5, pts=[(1305, 450)], lpos=0.0)
    p.edge(pk, wr, 'pk_data_q [64]', 'data')
    p.edge(co, dn, 'core_busy, rd_stall,<br>ev_*, done_*', 'status', s='b', t='l', sf=0.4, tf=0.7, pts=[(728, 540)], lpos=0.3)
    p.edge(dn, cs, 'done_i, events -&gt; ST_*, RD_STALL, WR_STALL', 'status', s='b', t='b', sf=0.5, tf=0.6,
           pts=[(1350, 600), (162, 600)], lpos=0.35)
    p.note(20, 640, 1700, 140,
           '<b>Command (128 bits, CMD3..CMD0, fields as wired into pim_core):</b> [3:0] op (1 LDW, 2 WRGB, 3 MACAB), [15:4] n, [31:16] rows, '
           '[48:32] xm [17], [63:49] base (bank word), [95:64] addr (DDR), [103:96] we, [111:104] xe, [119:112] fo.<br>'
           'Run: CTRL write s, queued commands go to pim_core from s + 1, run ends in e (above), CYCLES = e - s. RDROW (op 4) is not implemented '
           '(BAD_CMD). LDW runs once at initialization (36 commands, 36,629 cycles); per token WRGB + MACAB.<br>'
           'Measured (Questa, latency 1, docs/spec/pim.md 6.2): 260K token in one run 4,499 .. 4,506 CYCLES, one run per layer 4,663 .. 4,676, '
           'one run per call 5,822 .. 5,852; MAC cycles 4,072 / token.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 9 pim_core
# ---------------------------------------------------------------------------
def pim_core():
    p = Page('9 pim_core', 'pim_core: banks, global buffer, controller, gather (internal)',
             src(['rtl/l2/pim_core.sv'], 'NB 4, LB 16, DEPTH 4096 (AA 12), NMAX 1024 (GA 6), W_WORD = 8 LB + 16 = 144, '
                 'ACC_W 25, L_BANK = 3 + DOT_PIPE = 5, SCALE_PIPE 3, Y_DEPTH 32.'))
    p.group(240, 90, 1360, 650, 'pim_core', align='left')
    ct = p.box(300, 140, 220, 220, 'u_ctrl<br><b>pim_ctrl</b><br><br>LDW, WRGB, MACAB<br>bank write port,<br>lock-step MAC read,<br>'
               'gather schedule,<br>y credit (Y_DEPTH)<br>(page 10)', 'ctrl')
    rr = p.box(300, 440, 220, 100, 'read stream router<br>d_ready = gb_sel ? gb_ready<br>: ld_ready<br>rd_stall_o = d_ready &amp;&amp; !d_valid', 'ctrl')
    gb = p.box(640, 470, 190, 110, 'u_gb <b>pim_gb</b><br>x: 2 x ram_sdp 64 x 64<br>word = 16 int8<br>(page 11)', 'mem')
    bk = [p.box(900, 120 + 95 * b, 210, 80, 'u_bank[%d] <b>pim_bank</b><br>ram_sdp 4096 x 144,<br>mac_row LB 16, MAC_REG' % b, 'mem')
          for b in range(4)]
    gm = p.box(1220, 120, 150, 400, 'gather mux<br>(bank g_sel)<br><br>r_acc[g_sel] [25]<br>r_wm[g_sel] [16]', 'dp')
    sc = p.box(1440, 160, 130, 110, 'u_scale<br><b>gemv_scale</b><br>PIPE 3<br>+ ldl_q (g_last)', 'dp')
    yf = p.box(1440, 390, 130, 100, 'u_yfifo<br><b>sync_fifo</b><br>32 x 33<br>{last, y}', 'mem')
    p.port(ct, 'cmd_valid_i, cmd_op_i [4], rows [16], n [11],<br>base [12], addr [32], xm [17], we/xe/fo [8]', 'l', 0.3, 'ctrl', length=230)
    p.port(ct, 'cmd_ready_o', 'l', 0.55, 'ctrl', out=True, length=230)
    p.port(ct, 'rd_cmd_*_o, wr_cmd_*_o', 'l', 0.8, 'ctrl', out=True, length=230)
    p.port(rr, 'd_valid_i, d_data_i [64]', 'l', 0.4, 'data', length=230)
    p.port(rr, 'd_ready_o, rd_stall_o', 'l', 0.8, 'ctrl', out=True, length=230)
    p.port(ct, 'busy_o, ev_*_o, done_*_o', 't', 0.5, 'status', out=True, length=40)
    p.port(yf, 'y_valid_o, y_data_o [32],<br>y_last_o / y_ready_i', 'r', 0.5, 'data', out=True, length=150)
    p.edge(rr, ct, 'ld_valid_i, ld_data_i [64] (LDW)', 'data', s='t', t='b', sf=0.2, tf=0.2, lpos=-0.2)
    p.edge(ct, rr, 'gb_sel, ld_ready', 'ctrl', s='b', t='t', sf=0.8, tf=0.8, lpos=0.2)
    p.edge(rr, gb, 'wr_valid_i, wr_data_i [64]<br>(WRGB)', 'data', s='r', t='l', sf=0.6, tf=0.3)
    p.edge(ct, gb, 'gb_load, gb_n; gb_rd_en, gb_rd_addr [6]', 'ctrl', s='r', t='t', sf=0.93, tf=0.5, pts=[(735, 345)], lpos=0.5)
    p.edge(ct, bk[0], 'bw_en [4], bw_addr [12], bw_data [144]', 'data', s='r', t='l', sf=0.15, tf=0.5, lpos=0.0)
    p.edge(ct, bk[1], 'mr_en [4], mr_addr [12], mr_first, mr_last', 'ctrl', s='r', t='l', sf=0.45, tf=0.5, pts=[(560, 239), (560, 255)],
           lpos=0.35)
    p.edge(gb, bk[3], 'xw [128] to all 4 banks<br>(1 cycle after the read)', 'data', s='r', t='l', sf=0.3, tf=0.6,
           pts=[(860, 503), (860, 433)], lpos=0.1)
    for b in range(4):
        p.edge(bk[b], gm, 'r_acc[%d] [25], r_wm[%d] [16]' % (b, b), 'data', s='r', t='l', tf=(160 + 95 * b - 120) / 400.0)
    p.edge(ct, gm, 'g_valid, g_sel [2], g_last, g_xm [17], g_sh [10]', 'ctrl', s='r', t='t', sf=0.05, tf=0.5,
           pts=[(545, 151), (545, 105), (1295, 105)], lpos=0.3)
    p.edge(gm, sc, 'acc, wm, xm, sh', 'data', s='r', t='l', sf=(215 - 120) / 400.0)
    p.edge(sc, yf, 'sy [32], sv, s_last', 'data', s='b', t='t')
    p.edge(yf, ct, 'y_pop', 'status', s='b', t='r', sf=0.5, tf=0.75, pts=[(1505, 650), (585, 650), (585, 305)], lpos=0.3)
    p.note(240, 760, 1360, 70,
           'MACAB: rounds of NB rows; word w of round i is read from every bank b with i NB + b &lt; rows at base + i nw + w (nw = ceil(n/16)) '
           'together with gb word w. The 4 results are in MAC_REG L_BANK = 5 cycles after the round\'s last word and are gathered in bank order, '
           'one per cycle, through the shared gemv_scale. Measured (pim.md 6.1): C_mac = ceil(rows/4) ceil(n/16) + 12 (nw &gt;= 4, rows % 4 = 0).')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 10 pim_ctrl
# ---------------------------------------------------------------------------
def pim_ctrl():
    p = Page('10 pim_ctrl', 'pim_ctrl: command controller of the PIM core (internal)',
             src(['rtl/l1/pim_ctrl.sv'], 'NB 4 (BI_W 2), LB 16, DEPTH 4096, NMAX 1024, Y_DEPTH 32, L_BANK 5 -&gt; gather delay LD = 4. '
                 'LDW length by umul_seq: LDW_CYC = LB8_W + 1 (9 for NMAX 1024).'))
    p.group(200, 90, 1420, 690, 'pim_ctrl')
    fsm = p.box(260, 140, 260, 130, 'state_q (one command at a time)<br>S_IDLE -&gt; S_LDATA -&gt; S_LFILL<br>S_IDLE -&gt; S_XDATA (WRGB)<br>'
                'S_IDLE -&gt; S_MAC (MACAB)<br>back to S_IDLE', 'ctrl')
    cr = p.box(260, 330, 260, 130, 'command regs (at cmd_hs)<br>rows_q, nw_q = ceil(n/16),<br>nb8_q = ceil(n/8), nrnd_q,<br>'
               'nvl_q (rows of last round),<br>lmask_q, xm_q, sh_q = we+xe-fo', 'dp')
    um = p.box(260, 520, 260, 90, 'u_lmul <b>umul_seq</b><br>rows x (1 + ceil(n/8)) -&gt; lprod<br>LDW read bytes = 8 lprod', 'dp')
    rw = p.box(260, 660, 260, 90, 'rd / wr command regs<br>rdc_q, rdc_addr_q, rdc_bytes_q<br>wrc_q, wrc_addr_q, wrc_bytes_q = 4 rows', 'bus')
    ld = p.box(620, 140, 280, 150, 'LDW word assembly (S_LDATA)<br>lrow_q, lbeat_q, lwm_q (header),<br>llo_q (low beat), l_dm (lanes &gt;= n -&gt; 0)<br>'
               'word {tag, hi, lo} [144]<br>bank = row mod 4,<br>addr = rbase_q + word', 'dp')
    lf = p.box(620, 340, 280, 80, 'S_LFILL: zero words for the empty<br>slots of the last round (fb_q, fw_q)', 'ctrl')
    xg = p.box(620, 470, 280, 90, 'WRGB (S_XDATA)<br>gb_sel_o, gb_load_o, gb_n_o<br>xb_q: ev_wrgb every 4 gb beats', 'ctrl')
    mac = p.box(980, 140, 300, 170, 'MAC schedule (S_MAC)<br>rnd_q, w_q, abase_q<br>m_ok: first word only if<br>since_q + nw - 1 &gt;= NB and<br>'
                'yres_q + rows of round &lt;= Y_DEPTH<br>m_mask [4]: b &lt; m_nv', 'ctrl')
    dl = p.box(980, 380, 300, 110, 'gather delay line<br>dlv_q / dld_q [LD = 4]<br>{cl, nv, xm, sh} pushed with the<br>round\'s last word', 'ctrl')
    ga = p.box(980, 560, 300, 110, 'gather<br>ga_q, gcnt_q, gd_q<br>one bank per cycle, bank order<br>g_last = last round &amp;&amp; g_end', 'ctrl')
    p.port(fsm, 'cmd_valid_i, cmd_op_i, cmd_* fields', 'l', 0.4, 'ctrl', length=170)
    p.port(fsm, 'cmd_ready_o (S_IDLE, rules)', 'l', 0.75, 'ctrl', out=True, length=170)
    p.port(rw, 'rd_cmd_*_o, wr_cmd_*_o', 'l', 0.5, 'ctrl', out=True, length=170)
    p.port(ld, 'ld_valid_i, ld_data_i [64]', 't', 0.3, 'data', length=40)
    p.port(ld, 'bw_en_o [4], bw_addr_o [12], bw_data_o [144]', 't', 0.9, 'data', out=True, to=(1660, 88), pts=[(872, 88)])
    p.port(xg, 'gb_beat_i, gb_done_i', 'b', 0.3, 'status', length=40)
    p.port(mac, 'mr_en_o [4], mr_addr_o [12], mr_first_o, mr_last_o,<br>gb_rd_en_o, gb_rd_addr_o [6]', 'r', 0.5, 'ctrl', out=True,
           length=380)
    p.port(ga, 'g_valid_o, g_sel_o [2], g_last_o,<br>g_xm_o [17], g_sh_o [10]', 'r', 0.5, 'ctrl', out=True, length=380)
    p.port(mac, 'y_pop_i', 't', 0.8, 'status', length=40)
    p.edge(fsm, cr, 'cmd_hs', 'ctrl', s='b', t='t')
    p.edge(cr, um, 'rows, ceil(n/8) + 1', 'ctrl', s='b', t='t')
    p.edge(um, rw, 'lprod, lm_done', 'ctrl', s='b', t='t')
    p.edge(fsm, ld, 'S_LDATA', 'ctrl', s='r', t='l', sf=0.3, tf=0.2)
    p.edge(fsm, lf, 'S_LFILL', 'ctrl', s='r', t='l', sf=0.6, tf=0.5, pts=[(570, 218), (570, 380)], lpos=0.55)
    p.edge(fsm, xg, 'S_XDATA', 'ctrl', s='r', t='l', sf=0.85, tf=0.5, pts=[(555, 250), (555, 515)])
    p.edge(fsm, mac, 'S_MAC', 'ctrl', s='b', t='l', sf=0.92, tf=(300 - 140) / 170.0, pts=[(499, 300)], lpos=0.6)
    p.edge(cr, mac, 'nw_q, nrnd_q, nvl_q', 'ctrl', s='r', t='b', sf=0.15, tf=0.1, pts=[(595, 350), (595, 322), (1010, 322)], lpos=0.6)
    p.edge(mac, dl, 'dlv_in = issue &amp;&amp; last word', 'ctrl', s='b', t='t')
    p.edge(dl, ga, 'dlv_q[3], dld_q[3]', 'ctrl', s='b', t='t')
    p.note(200, 800, 1420, 50,
           'A MACAB is accepted only when the write command of the previous MACAB has been taken. idle_o = S_IDLE &amp;&amp; yres_q == 0 &amp;&amp; !wrc_q. '
           'Events: ev_mac = issue, ev_wrgb, ev_rdmac = ga_q, done_ldw / done_wrgb / done_mac (CSR ST_* counters, golden bank_stat_t).')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 11 pim_bank + pim_gb
# ---------------------------------------------------------------------------
def pim_bank():
    p = Page('11 pim_bank+gb', 'pim_bank (one bank) and pim_gb (global buffer): internal',
             src(['rtl/l1/pim_bank.sv', 'rtl/l1/pim_gb.sv', 'rtl/l1/mac_row.sv'],
                 'LB 16, DEPTH 4096, NMAX 1024, DOT_PIPE 2; W_WORD 144 = 16 int8 lanes + 16-bit tag (row mantissa wm in the first word '
                 'of a row, BRAM parity bits). LATENCY = 3 + DOT_PIPE = 5 (last word read -&gt; res_valid_o).'))
    p.group(240, 90, 1300, 330, 'pim_bank')
    rm = p.box(290, 150, 200, 110, 'u_ram <b>ram_sdp</b><br>4096 x 144<br>RD_LAT 1 (read-first)', 'mem')
    al = p.box(560, 300, 200, 90, 'v1_q, first1_q, last1_q<br>(control aligned with<br>the RAM output)', 'ctrl')
    wm = p.box(560, 140, 200, 100, 'wm_beat = first1_q ?<br>tag [143:128] : wm_hold_q<br>wm_dl [3]', 'dp')
    mc = p.box(840, 200, 200, 130, 'u_mac <b>mac_row</b><br>LANES 16, int8 x int8<br>dotp PIPE 2,<br>acc [25], LATENCY 3', 'dp')
    mr = p.box(1110, 200, 190, 130, 'MAC_REG<br>res_v_q, res_acc_q [25],<br>res_wm_q [16]<br>(held until the next<br>row ends)', 'dp')
    p.port(rm, 'we_i, waddr_i [12], wdata_i [144]', 'l', 0.3, 'data', length=180)
    p.port(rm, 're_i, raddr_i [12]', 'l', 0.75, 'ctrl', length=180)
    p.port(al, 'first_i, last_i', 'l', 0.5, 'ctrl', length=450)
    p.port(mc, 'x_i [128] (gb word, 1 cycle after re_i)', 'b', 0.5, 'data', length=110)
    p.port(mr, 'res_valid_o, res_acc_o [25],<br>res_wm_o [16]', 'r', 0.5, 'data', out=True, length=200)
    p.edge(rm, mc, 'rdata [127:0] (a_i)', 'data', s='r', t='l', sf=0.8, tf=0.2, pts=[(800, 238), (800, 226)])
    p.edge(rm, wm, 'tag [143:128]', 'data', s='r', t='l', sf=0.25, tf=0.4)
    p.edge(al, mc, 'valid, first, last', 'ctrl', s='r', t='l', tf=0.8, pts=[(800, 345), (800, 304)])
    p.edge(wm, mr, 'wm_dl[2] [16]', 'data', s='t', t='t', pts=[(660, 120), (1205, 120)])
    p.edge(mc, mr, 'acc [25], acc_valid', 'data')

    p.group(240, 480, 1300, 320, 'pim_gb')
    gc = p.box(290, 540, 220, 120, 'load control<br>busy_q, cnt_q, nb_q = ceil(n/8),<br>lmask_q (last beat lanes -&gt; 0)<br>'
               'wr_ready_o = busy_q<br>waddr = cnt_q &gt;&gt; 1', 'ctrl')
    lo = p.box(640, 520, 190, 90, 'u_lo <b>ram_sdp</b><br>64 x 64 (NMAX/16)<br>low half of a word', 'mem')
    hi = p.box(640, 650, 190, 90, 'u_hi <b>ram_sdp</b><br>64 x 64<br>high half of a word', 'mem')
    vd = p.box(930, 570, 220, 120, 'read: rd_word_o [128] =<br>{vhi_q ? hi : 0, vlo_q ? lo : 0}<br>vlo_q / vhi_q: beat 2w / 2w+1<br>'
               'written since load_i (&lt; cnt_q)', 'dp')
    p.port(gc, 'load_i, n_i [11]', 't', 0.5, 'ctrl', length=40)
    p.port(gc, 'wr_valid_i, wr_data_i [64]', 'l', 0.5, 'data', length=180)
    p.port(gc, 'busy_o, done_o', 'b', 0.5, 'status', out=True, length=40)
    p.port(lo, 'rd_en_i, rd_addr_i [6] (both RAMs)', 't', 0.5, 'ctrl', length=40)
    p.port(vd, 'rd_word_o [128]', 'r', 0.5, 'data', out=True, length=200)
    p.edge(gc, lo, 'beat cnt_q[0] = 0', 'data', s='r', t='l', sf=0.3, tf=0.5)
    p.edge(gc, hi, 'beat cnt_q[0] = 1', 'data', s='r', t='l', sf=0.8, tf=0.5, pts=[(580, 636), (580, 695)])
    p.edge(lo, vd, 'rdata [64]', 'data', s='r', t='l', tf=0.25, pts=[(880, 565), (880, 600)])
    p.edge(hi, vd, 'rdata [64]', 'data', s='r', t='l', tf=0.75, pts=[(880, 695), (880, 660)])
    p.edge(gc, vd, 'cnt_q (valid half-words)', 'status', s='b', t='b', sf=0.2, tf=0.5, pts=[(334, 775), (1040, 775)], lpos=0.6)
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 12 attn_top
# ---------------------------------------------------------------------------
def attn_top():
    p = Page('12 attn_top', 'attn_top: attention IP (internal), KV in DDR (KV_SRC 1, build A) or in BRAM (KV_SRC 0, build P)',
             src(['rtl/l3/attn_top.sv', 'docs/spec/attn.md'],
                 'Build A: H_PAR 1, KV_SRC 1, HS_MAX 64, TMAX 512, CH 16. Build P: H_PAR 2, KV_SRC 0, HS_MAX 8, TMAX 512, NKV 4, NL 5, '
                 'KW 12, VW 8. Both: KL 8, DOT_PIPE 2, SH_PIPE 1, RS_PIPE 1, LUT_PIPE 2, OUT_DEPTH 16, MAX_BURST 16, OUTS 4.'))
    p.group(20, 80, 1700, 640, 'attn_top', align='left')
    ax = p.box(50, 140, 150, 80, 'u_axil<br><b>axil_slave</b>', 'bus')
    cs = p.box(50, 280, 160, 250, 'u_csr<br><b>attn_csr</b><br><br>op 1 ATTN, 2 KVW<br>check CHK_CYC<br>10 (KV_SRC 0) /<br>18 (KV_SRC 1)<br>'
               '(umul_seq x 9,<br>udiv_seq u_div)<br>products seqhs_o,<br>ths_o, kw0_o', 'bus')
    p.port(ax, 's_axi_* [12] / [32]', 'l', 0.5, 'data', length=50)
    p.group(250, 110, 900, 400, 'g_eng[e], e &lt; H_PAR', align='left')
    sq = p.box(280, 160, 210, 140, 'head sequencer es_q<br>ES_IDLE, ES_SCAN, ES_QCMD,<br>ES_QHDR, ES_START, ES_RUN,<br>ES_DONE<br>'
               'heads h: (h / KVMUL) mod H_PAR = e<br>kvh_q; address = base + stride', 'ctrl')
    rd = p.box(570, 160, 170, 100, 'u_rd <b>axi_rd_eng</b><br>read port e', 'bus')
    qa = p.box(570, 340, 170, 90, 'q assembly<br>qph_q, qlo_q:<br>2 beats -&gt; 8 lanes x 16 b', 'dp')
    kr = p.box(820, 140, 300, 90, 'KV_SRC 1 (build A): u_kvr <b>kv_rd</b><br>K / ks / vs / V read commands,<br>pass stream (page 15)', 'ctrl')
    co = p.box(860, 280, 220, 190, 'u_core <b>attn_core</b><br><br>Q, P1 (K pass), P2,<br>DIV, P3 (V pass), O<br>(page 13)', 'dp')
    kv = p.box(860, 570, 260, 110, 'KV_SRC 0 (build P): u_kvs <b>kv_store</b><br>NKV 4 x ram_sdp 2560 x 210<br>H_PAR read ports (port e = engine e)<br>(page 15)', 'mem')
    kw = p.box(500, 570, 270, 110, 'KVW path (KV_SRC 0, read port 0)<br>kwc_*: 4 commands per kv head<br>(K row, V row, ks, vs)<br>kwd_*: beats -&gt; one kv_store word', 'ctrl')
    ar = p.box(1220, 200, 200, 130, 'write arbiter<br>g_act_q, g_sel_q: one engine\'s<br>stream at a time (p, then o)<br>wc_n_q, wc_p_q,<br>g_pa_q, g_oa_q', 'ctrl')
    pk = p.box(1220, 400, 200, 80, 'packer<br>two 32-bit values per beat', 'dp')
    wr = p.box(1500, 400, 170, 80, 'u_wr <b>axi_wr_eng</b><br>(p, o)', 'bus')
    p.port(rd, 'm_axi_ar* / r* [H_PAR][64]', 't', 0.5, 'data', out=True, length=70)
    p.port(wr, 'm_axi_aw* / w* / b* [64]', 'r', 0.5, 'data', out=True, length=40)
    p.edge(ax, cs, 'register strobes / rd_data', 'ctrl', s='b', t='t', both=True)
    p.edge(cs, sq, 'go_q, d_*', 'ctrl', s='r', t='l', sf=0.1, tf=0.5, pts=[(230, 305), (230, 230)], lpos=0.0)
    p.edge(sq, rd, 'q rec. cmd', 'ctrl', sf=0.25, tf=0.3)
    p.edge(kr, rd, 'rc_*', 'ctrl', s='l', t='r', sf=0.4, tf=0.25)
    p.edge(rd, qa, 'd_data [64] (qph_q)', 'data', s='b', t='t')
    p.edge(rd, kr, 'd_data', 'data', s='r', t='l', sf=0.75, tf=0.85, pts=[(780, 235), (780, 217)])
    p.edge(qa, co, 'q_data_i [128]', 'data', s='r', t='l', sf=0.5, tf=(385 - 280) / 190.0)
    p.edge(sq, co, 'c_start, qm_q, qe_q (header)', 'ctrl', s='b', t='l', sf=0.6, tf=(450 - 280) / 190.0, pts=[(406, 450)], lpos=0.3)
    p.edge(kr, co, 'c_kv_d [128], c_km, c_ke, c_vm, c_ve', 'data', s='b', t='t', sf=(940 - 820) / 300.0, tf=(940 - 860) / 220.0, lpos=-0.4)
    p.edge(co, kr, 'kvreq (pass)', 'ctrl', s='t', t='b', sf=(1050 - 860) / 220.0, tf=(1050 - 820) / 300.0, lpos=0.4)
    p.edge(co, kv, 'kvreq, kv_* stream (port e)', 'data', s='b', t='t', sf=0.5, tf=(970 - 860) / 260.0, both=True)
    p.edge(rd, kw, 'KVW cmds / rows (engine 0)', 'data', s='l', t='t', sf=0.85, tf=(530 - 500) / 270.0, pts=[(530, 245)], both=True,
           lpos=0.6)
    p.edge(kw, kv, 'kw_w_valid, kw_w_kvh, kw_k,<br>kw_v [128], kw_km .. kw_ve', 'data')
    p.edge(co, ar, 'o_data [32], o_last, o_is_o', 'data', s='r', t='l', sf=0.3, tf=0.6)
    p.edge(ar, pk, 'in_data [32]', 'data', s='b', t='t')
    p.edge(ar, wr, 'wcmd (p: 4 T B,<br>o: 4 hs B)', 'ctrl', s='r', t='t', sf=0.5, pts=[(1585, 265)], lpos=0.5)
    p.edge(pk, wr, 'pk_data_q [64]', 'data')
    p.edge(wr, cs, 'run end e (ATTN: sequencers done, no grant, packer empty, last B; KVW: last word), RD_STALL (core waits for KV), '
           'WR_STALL, RD/WR_RESP', 'status', s='b', t='b', sf=0.5, tf=0.6, pts=[(1585, 700), (146, 700)], lpos=0.0)
    p.note(20, 740, 1700, 90,
           'op ATTN: heads HEAD0 .. HEAD0 + NHEAD - 1 of one layer, T positions; q record of head h at Q_ADDR + h QB, o of head h at O_ADDR + 4 hs h, '
           'p at P_ADDR + h 8 ceil(T/2) if FMT.p_en. KV_SRC 1: the golden KV layout in DDR, kv head j position t at K_ADDR + (j SEQ + t) hs ek. '
           'op KVW (KV_SRC 0): kv heads of position POS -&gt; kv_store at LAYER x TMAX + POS. u_csr -&gt; sequencers: go_q and the latched '
           'descriptor d_* (Q/O/P/K/V/KS/VS_ADDR, T, HS, FMT, HEAD, LAYER, SEQ, POS, KVH) and the products ths, seqhs, kw0. q record QB = 8 + 2 hs B.<br>'
           'Measured (Questa, latency 1, attn.md 6.2): 260K BRAM H_PAR 2 token T 512 32,470 CYCLES; 15M DDR H_PAR 1 T 256 198,403; KVW op 48.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 13 attn_core
# ---------------------------------------------------------------------------
def attn_core():
    p = Page('13 attn_core', 'attn_core: attention of one head (internal)',
             src(['rtl/l2/attn_core.sv'], 'KL = VL = 8, TMAX 512 (TW 10), HS_MAX 64 (A) / 8 (P) (HS_W 7 / 4), DOT_PIPE 2, SH_PIPE 1, '
                 'RS_PIPE 1, LUT_PIPE 2, OUT_DEPTH 16, ACC_W 60, SUM_W = 17 + log2 TMAX = 26.'))
    p.group(220, 80, 1420, 690, 'attn_core')
    fs = p.box(270, 120, 270, 130, 'st_q (pass FSM)<br>S_IDLE -&gt; S_Q -&gt; S_P1 -&gt; S_P1W<br>-&gt; S_P2 -&gt; S_P2W -&gt; S_DIV -&gt; S_DIVW<br>'
               '-&gt; S_P3 -&gt; S_P3W -&gt; S_OD -&gt; S_FIN<br>req_k_q (at start), req_v_q (P2)', 'ctrl')
    cf = p.box(620, 120, 230, 130, 'cfg (at start_i)<br>T_q, hs_q, qm_q, qe_q, pen_q<br>d0_q = kb &gt; 8 ? 2 kb - 17 : 0<br>'
               'counters b_q, t_q, sc_q,<br>oi_q, wc_q', 'ctrl')
    sc = p.box(270, 330, 200, 130, 'u_score <b>attn_score</b><br>q regs, dotp KL lanes 16 x 16<br>s = sat32(rshr(rshr(dot, d0)<br>'
               'x qm km, qe + ke - d0 - 16))<br>mx, emin, mmax, have', 'dp')
    pb = p.box(560, 330, 180, 90, 'u_pbuf <b>ram_sdp</b><br>512 x 32<br>P1: s, P2: e', 'mem')
    vb = p.box(560, 470, 180, 90, 'u_vbuf <b>ram_sdp</b><br>512 x 25 {ve, vm}', 'mem')
    ex = p.box(830, 280, 190, 90, 'u_exp <b>exp_unit</b><br>e = 2^-(s - mx) [17]<br>LATENCY 4', 'dp')
    sm = p.box(830, 560, 190, 80, 'sum_q [26] += e (P2)<br>g_q = 17 - bitlen(mmax)', 'dp')
    dv = p.box(830, 670, 190, 80, 'u_div <b>udiv_seq</b><br>R = 2^48 / sum<br>Q_W 33, CYCLES 34', 'dp')
    va = p.box(1110, 400, 200, 150, 'u_vacc <b>attn_vacc</b><br>p = (e R + 2^31) &gt;&gt; 32<br>w = rshr(p vm, ve - emin - G)<br>'
               'acc[i] += w V (VL lanes)<br>o = sat32(rshr(acc, emin + G))', 'dp')
    of = p.box(1390, 420, 170, 110, 'u_ofifo <b>sync_fifo</b><br>16 x 34<br>{is_o, last, data}<br>credit: infl_q', 'mem')
    p.port(cf, 'start_i, t_i [10], hs_i [HS_W], kb_i [5],<br>qm_i [17], qe_i [8], p_en_i', 't', 0.5, 'ctrl', length=40)
    p.port(fs, 'busy_o, done_o', 't', 0.5, 'status', out=True, length=40)
    p.port(fs, 'kvreq_valid_o, kvreq_pass_o / kvreq_ready_i', 'l', 0.5, 'ctrl', out=True, length=170)
    p.port(sc, 'q_valid_i, q_data_i [128] (S_Q)', 'l', 0.3, 'data', length=170)
    p.port(sc, 'kv_valid_i, kv_data_i [128], kv_km_i,<br>kv_ke_i, kv_vm_i, kv_ve_i (P1)', 'l', 0.75, 'data', length=170)
    p.port(va, 'kv beats of P3 (V lanes)', 'b', 0.75, 'data', length=210)
    p.port(of, 'out_valid_o, out_data_o [32], out_last_o,<br>out_is_o_o / out_ready_i', 'b', 0.5, 'data', out=True, length=230)
    p.edge(fs, cf, 'state', 'ctrl', both=True)
    p.edge(fs, sc, 'clr_i, q_we_i (S_Q), k_valid_i (S_P1)', 'ctrl', s='b', t='t', sf=0.25, tf=0.3)
    p.edge(sc, pb, 's [32] (s_valid)', 'data', sf=0.5, tf=0.6)
    p.edge(sc, vb, 's_vm, s_ve', 'data', s='r', t='l', sf=0.8, tf=0.4, pts=[(515, 434), (515, 506)])
    p.edge(pb, ex, 's[t] (P2 read)', 'data', s='r', t='l', sf=(340 - 330) / 90.0, tf=(340 - 280) / 90.0, lpos=-0.3)
    p.edge(sc, ex, 'mx [32]', 'data', s='t', t='t', sf=0.8, tf=0.3, pts=[(430, 265), (887, 265)])
    p.edge(ex, pb, 'e [17] (P2 write)', 'data', s='l', t='r', sf=(362 - 280) / 90.0, tf=(362 - 330) / 90.0, lpos=0.3, ldy=10)
    p.edge(ex, sm, 'e_valid, e', 'data', s='b', t='t', lpos=0.6)
    p.edge(sc, sm, 'mmax, emin, have', 'status', s='b', t='l', sf=0.7, tf=0.5, pts=[(410, 740), (790, 740), (790, 600)], lpos=0.3)
    p.edge(sm, dv, 'sum_q [26]', 'data', s='b', t='t')
    p.edge(dv, va, 'r_q [33]', 'data', s='r', t='b', sf=0.5, tf=0.35, pts=[(1180, 710)])
    p.edge(sm, va, 'emin_q, g_q', 'ctrl', s='r', t='b', sf=0.5, tf=0.2, pts=[(1150, 600)], lpos=0.0)
    p.edge(pb, va, 'e[t] = pb_rd [16:0] (P3)', 'data', s='r', t='l', sf=(410 - 330) / 90.0, tf=25 / 150.0,
           pts=[(1060, 410), (1060, 425)], lpos=0.3)
    p.edge(vb, va, 'vm, ve [t] (P3)', 'data', s='r', t='l', sf=(515 - 470) / 90.0, tf=(515 - 400) / 150.0, lpos=0.3)
    p.edge(va, of, 'p (p_en), o', 'data', s='r', t='l', sf=0.45, tf=0.4)
    p.note(220, 790, 1420, 60,
           'Measured cycle count (attn.md 6.1, tb_attn_core STALL=0): C = (T + 1) ceil(hs/8) + T + T ceil(hs/8) + hs + C0, C0 = 54 + DOT + SH + RS + LUT PIPE = 60; '
           '260K (hs 8): C = 3T + 69. P1 and P2 never stall; P3 takes a position only with output credit; the K request is made at start, V when P2 starts.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 14 attn leaves
# ---------------------------------------------------------------------------
def attn_leaves():
    p = Page('14 attn leaves', 'attn_score, exp_unit, attn_vacc: stages and widths (internal)',
             src(['rtl/l1/attn_score.sv', 'rtl/l1/exp_unit.sv', 'rtl/l0/lut_lerp.sv', 'rtl/l1/attn_vacc.sv'],
                 'KL = VL = 8, DOT_PIPE 2, SH_PIPE 1, RS_PIPE 1, LUT_PIPE 2, ACC_W 60. One box = one register stage unless marked comb. '
                 'NG = ceil(HS_MAX / 8).'))

    def chain(y, name, items, kinds, h=90, w=200, gap=50, x0=260):
        p.group(x0 - 30, y - 50, len(items) * (w + gap) + 20, h + 80, name, align='left')
        bs = []
        for i, t in enumerate(items):
            bs.append(p.box(x0 + i * (w + gap), y, w, h, t, kinds[i] if isinstance(kinds, list) else kinds))
        return bs

    s = chain(150, 'attn_score (P1, one K beat per cycle)', [
        'u_dot <b>dotp</b><br>8 x (16 x 16) products<br>-&gt; reg (PIPE 2)',
        'adder tree (3 levels)<br>-&gt; dsum [35]',
        'stage A: acc_q [35 + log2(NG+1)]<br>= first ? dsum : acc + dsum<br>emin_q, mmax_q, have_q',
        'stage B: u_rd0 rshr_sat<br>r = rshr(acc, d0) [24]<br>cB = qm x km [34]',
        'stage C: x_q [58] = r x cB<br>shC = qe + ke - d0 - 16',
        'stage D: u_rs rshr_sat<br>s = sat32(rshr(x, sh))<br>mx_q: running max of s'], 'dp')
    for i in range(5):
        p.edge(s[i], s[i + 1], ['sum per lane', 'dsum, dv', 'acc_q, pa_q', 'r, cB, rv', 'x_q, xv_q'][i], 'data')
    p.port(s[0], 'k_data_i [128], q_r[g]', 'l', 0.5, 'data', length=60)
    p.port(s[5], 's_o [32]', 'b', 0.5, 'data', out=True, length=40)
    e = chain(390, 'exp_unit + lut_lerp FUNC 0 EXP2N (P2, one score per cycle)', [
        'd = s - mx, clamp &gt;= -2^30<br>prod_q [49] = d x 47274',
        'u_rs rshr_sat (RS_PIPE 1)<br>w = rshr(prod, 15) [40]<br>u = (uint32) -w',
        'u_lut stage 1: table read<br>idx = u[15:8], pair<br>(T[idx], T[idx+1]), 256 x 34',
        'stage 2 (PIPE 2): lerp<br>e = a - (((a-b) fr + 128) &gt;&gt; 8)',
        'output (comb):<br>y = I &gt;= 18 ? 0 : rshr(e, I)<br>e_o [17] Q16'], 'dp')
    for i in range(4):
        p.edge(e[i], e[i + 1], ['prod_q', 'w, vw', 'a, b, fr, I', 'e'][i], 'data')
    p.port(e[0], 's_i, mx_i [32]', 'l', 0.5, 'data', length=60)
    v = chain(630, 'attn_vacc (P3, one V beat per cycle; e, vm, ve with the first beat of a position)', [
        'stage 1: e x R<br>(17 x 33)',
        'stage 2: p = (eR + 2^31) &gt;&gt; 32<br>p_valid_o, p_o (LAT_P 2)',
        'stage 3: p x vm',
        'stage 4: u_w rshr_sat<br>w = rshr(p vm, ve - emin - G)<br>[36], held for later beats',
        'stage 5: m5[l] = w x V[l]<br>[52], 8 lanes',
        'stage 6: acc_q [NG][8] [60]<br>+= m5 (LAT_MAC 6)<br>o read: mux + u_o rshr_sat<br>(LAT_O 2)'], 'dp')
    for i in range(5):
        p.edge(v[i], v[i + 1], ['', 'p', 'p vm', 'w', 'm5'][i] or 'eR', 'data')
    p.port(v[0], 'b_e_i [17], r_i [33], b_v_i [128]', 'l', 0.5, 'data', length=60)
    p.port(v[5], 'o_o [32] (o_idx_i)', 'b', 0.5, 'data', out=True, length=40)
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 15 kv source
# ---------------------------------------------------------------------------
def kv_source():
    p = Page('15 kv source', 'kv_store (KV in BRAM, build P) and kv_rd (KV in DDR, build A): internal',
             src(['rtl/l2/kv_store.sv', 'rtl/l2/kv_rd.sv'],
                 'kv_store: NKV 4, NL 5, SEQ = TMAX 512, KL 8, KW 12, VW 8, H_PAR 2, FIFO_D 4. kv_rd: KL 8, HS_MAX 64, TMAX 512, CH 16.'))
    p.group(230, 80, 1340, 330, 'kv_store (KV_SRC 0)')
    wp = p.box(280, 140, 220, 110, 'word packing<br>K lanes 8 x 12, V lanes 8 x 8,<br>ks (17 + 8), vs (17 + 8)<br>WW = 210 bits', 'dp')
    rm = p.box(590, 120, 230, 150, 'g_ram[j] u_ram <b>ram_sdp</b><br>j &lt; NKV = 4<br>2560 x 210<br>(addr = layer x SEQ + pos)<br>'
               'RAM j read by port j mod H_PAR', 'mem')
    pt = p.box(910, 120, 220, 150, 'g_port[p] (p &lt; H_PAR)<br>t_q, ti_q, rk_q<br>issue while the FIFO has room<br>'
               'decode: K or V lanes<br>sign-extended to 16 b', 'ctrl')
    ff = p.box(1210, 140, 200, 110, 'u_f <b>sync_fifo</b><br>FIFO_D 4 x 178<br>(8 x 16 + 2 x 25)', 'mem')
    p.port(wp, 'w_valid_i, w_kvh_i, w_layer_i, w_pos_i, w_k_i,<br>w_v_i [128], w_km_i, w_ke_i, w_vm_i, w_ve_i', 'l', 0.5, 'data', length=200)
    p.port(pt, 'rq_valid_i [H_PAR], rq_pass_i, rq_kvh_i,<br>rq_layer_i, rq_t_i / rq_ready_o', 'b', 0.5, 'ctrl', length=170)
    p.port(ff, 'kv_valid_o, kv_data_o [128], kv_km_o,<br>kv_ke_o, kv_vm_o, kv_ve_o [H_PAR]', 'r', 0.5, 'data', out=True, length=190)
    p.edge(wp, rm, 'wdata [210], we [j]', 'data')
    p.edge(pt, rm, 'raddr, re', 'ctrl', s='l', t='r', sf=0.8, tf=0.8)
    p.edge(rm, pt, 'rdata [210]', 'data', s='r', t='l', sf=0.3, tf=0.3)
    p.edge(pt, ff, 'beat [178]', 'data', s='r', t='l', sf=0.5, tf=0.5)

    p.group(230, 470, 1340, 330, 'kv_rd (KV_SRC 1, one per engine)')
    rq = p.box(280, 540, 220, 130, 'request regs (rq_*)<br>pass, T, hs, ths = T x hs,<br>ek2 / ev2, kaddr, vaddr,<br>ksaddr, vsaddr', 'ctrl')
    cg = p.box(590, 520, 250, 170, 'command generator<br>cact_q, ck_q (0 ks, 1 vs, 2 K rows),<br>ct0_q (chunk of CH 16 pos.),<br>'
               'koff_q += CH hs ek<br>K pass: 3 cmds per chunk<br>V pass: 1 cmd, T hs ev B', 'ctrl')
    ds = p.box(930, 520, 250, 170, 'data path<br>ds_q (ks, vs, elements),<br>skm / ske / svm / sve [CH]<br>'
               'dh_q, half_q: 2-byte elements<br>= 2 input beats per output', 'dp')
    ob = p.box(1260, 560, 170, 100, 'output regs<br>ov_q, od_q [128],<br>oks_q, ovs_q', 'dp')
    p.port(rq, 'rq_valid_i, rq_pass_i, rq_t_i, rq_hs_i,<br>rq_ths_i, addresses / rq_ready_o', 'l', 0.5, 'ctrl', length=200)
    p.port(cg, 'rc_valid_o, rc_addr_o [32], rc_bytes_o<br>/ rc_ready_i (to axi_rd_eng)', 'b', 0.5, 'ctrl', out=True, length=140)
    p.port(ds, 'd_valid_i, d_data_i [64] / d_ready_o', 'b', 0.5, 'data', length=140)
    p.port(ob, 'kv_valid_o, kv_data_o [128], kv_km_o,<br>kv_ke_o, kv_vm_o, kv_ve_o', 'r', 0.5, 'data', out=True, length=170)
    p.edge(rq, cg, 'request', 'ctrl')
    p.edge(cg, ds, 'pass, chunk', 'ctrl')
    p.edge(ds, ob, 'beat', 'data')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 16 vec_top
# ---------------------------------------------------------------------------
def vec_top():
    p = Page('16 vec_top', 'vec_top: vector IP (internal)',
             src(['rtl/l3/vec_top.sv', 'rtl/l3/vec_csr.sv', 'docs/spec/vec.md'],
                 'N_MAX 1024, IDX_W 16, LUT_PIPE 2, Q_DEPTH 8, MAX_BURST 16, OUTS 4, RD_FIFO 64, WR_FIFO 32. One HP port '
                 '(HP3 in both builds).'))
    p.group(20, 80, 1700, 560, 'vec_top', align='left')
    ax = p.box(50, 140, 150, 80, 'u_axil<br><b>axil_slave</b>', 'bus')
    cs = p.box(50, 280, 170, 230, 'u_csr<br><b>vec_csr</b><br><br>op 1 RMSNORM, 2 SWIGLU,<br>3 ACTQ, 4 ARGMAX<br>1-cycle check (v = s + 1)<br>'
               'IN0/IN1/OUT/SCL_ADDR,<br>N, FMT, EXP, EPSC<br>ARGMAX_IDX / VAL', 'bus')
    p.port(ax, 's_axi_* [12] / [32]', 'l', 0.5, 'data', length=50)
    rs = p.box(310, 150, 220, 110, 'read sequencer<br>rc_n_q, rc_k_q<br>IN0: 4N B, then IN1:<br>RMSNORM 2N B, SWIGLU 4N B', 'ctrl')
    rd = p.box(620, 150, 170, 100, 'u_rd<br><b>axi_rd_eng</b>', 'bus')
    co = p.box(880, 250, 220, 210, 'u_core<br><b>vec_core</b><br><br>unpacker, rms_front,<br>swi_front, actq_core,<br>argmax_red<br>(pages 17, 18)', 'dp')
    ws = p.box(310, 380, 220, 110, 'write sequencer<br>wc_n_q, wc_k_q<br>OUT: N qb B (ARGMAX 4 B),<br>then SCL: 8 B', 'ctrl')
    pk = p.box(1190, 250, 220, 140, 'packer ph_q<br>PK_Q: 8 int8 / 4 int16 q per beat<br>PK_S: scale beat {e, m}<br>'
               'PK_A: argmax beat {0, idx}<br>PK_D: done', 'dp')
    wr = p.box(1500, 260, 180, 100, 'u_wr<br><b>axi_wr_eng</b>', 'bus')
    dn = p.box(1190, 450, 260, 100, 'run end<br>run_done = busy &amp;&amp; core done (cd_q)<br>&amp;&amp; PK_D &amp;&amp; packer empty<br>'
               '&amp;&amp; no write cmd left &amp;&amp; wr idle', 'ctrl')
    p.port(rd, 'm_axi_ar* / r* [64]', 't', 0.5, 'data', out=True, length=70)
    p.port(wr, 'm_axi_aw* / w* / b* [64]', 't', 0.5, 'data', out=True, length=70)
    p.edge(ax, cs, 'register strobes / rd_data', 'ctrl', s='b', t='t', both=True)
    p.edge(cs, rs, 'start (v), op, n, IN0/IN1', 'ctrl', s='r', t='l', sf=0.1, tf=0.5, pts=[(260, 303), (260, 205)])
    p.edge(cs, ws, 'start, OUT/SCL, qb', 'ctrl', s='r', t='l', sf=0.7, tf=0.5, pts=[(260, 441), (260, 435)])
    p.edge(cs, co, 'start, op, n, f, qmax, ge, epsc', 'ctrl', s='b', t='b', sf=0.6, tf=0.3, pts=[(152, 580), (946, 580)], lpos=0.3)
    p.edge(rs, rd, 'cmd (addr, bytes)', 'ctrl')
    p.edge(rd, co, 'd_valid, d_data [64], d_last', 'data', s='r', t='t', sf=0.5, tf=0.5, pts=[(990, 200)])
    p.edge(co, rd, 'd_ready (beat pop)', 'ctrl', s='l', t='b', sf=0.2, tf=0.5, pts=[(705, 292)])
    p.edge(co, pk, 'q_valid, q [16]', 'data', s='r', t='l', sf=0.15, tf=0.2)
    p.edge(co, pk, 'm [17], e [10], scl_valid; am_idx', 'data', s='r', t='l', sf=0.55, tf=0.75, pts=[(1145, 365), (1145, 355)], lpos=-0.3)
    p.edge(ws, wr, 'wcmd (addr, bytes)', 'ctrl', s='b', t='b', sf=0.5, tf=0.5, pts=[(420, 610), (1590, 610)], lpos=0.6)
    p.edge(pk, wr, 'pk_data_q [64]', 'data', sf=0.3, tf=0.4)
    p.edge(co, dn, 'done (cd_q)', 'status', s='b', t='l', sf=0.8, tf=0.5, pts=[(1056, 500)])
    p.edge(dn, cs, 'done_i, RD_STALL (rd busy &amp;&amp; d_want &amp;&amp; !d_valid), WR_STALL', 'status', s='t', t='r', sf=0.85,
           tf=0.95, pts=[(1411, 420), (1150, 420), (1150, 530), (300, 530), (300, 498)], lpos=0.5)
    p.note(20, 660, 1700, 110,
           'Call: CTRL write s, verdict v = s + 1, start in v starts vec_core and both sequencers; end e (above), CYCLES = e - s. Buffers are the golden '
           'layouts: RMSNORM x int32 [N] + g int16 [N] -&gt; q int8 [N] + scale {m, e}; SWIGLU h1, h3 int32 [N] -&gt; q int8 + scale; ACTQ v int32 [N] -&gt; '
           'q int8 (qmax 127) or int16 (2047, 32767) + scale; ARGMAX v int32 [N] -&gt; idx int32.<br>'
           'Measured (Questa, latency 1, vec.md 6): vec_core RMSNORM 4n + 87, SWIGLU 3n + 67, ACTQ 2n + 59, ARGMAX n + 1; vec_top CYCLES = 1 + C + 11 '
           '+ max(L_last, 2) (ARGMAX n + 15); token sum 260K 15,680, 15M 85,741.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 17 vec_core
# ---------------------------------------------------------------------------
def vec_core():
    p = Page('17 vec_core', 'vec_core: vector kernel core (internal)',
             src(['rtl/l2/vec_core.sv'], 'N_MAX 1024 (AW 10), IDX_W 16, LUT_PIPE 2, Q_DEPTH 8. Core op 0 RMSNORM, 1 SWIGLU, 2 ACTQ, 3 ARGMAX '
                 '(the CSR op minus 1). One element per cycle at most.'))
    p.group(240, 80, 1380, 640, 'vec_core')
    cl = p.box(290, 130, 230, 110, 'call state<br>busy_q, op_q, n_q<br>go = start_i &amp;&amp; (!busy_q || done)<br>done = actq / argmax done', 'ctrl')
    up = p.box(290, 320, 230, 170, 'unpacker<br>k_q (command 0 / 1), ek_q,<br>cnt_q, lane_q<br>esz 4: 2 lanes per beat,<br>'
               'esz 2 (RMSNORM g): 4 lanes<br>pop = last lane or last element<br>e_ready = op mux of r_ready,<br>s_ready, a_vready, 1', 'ctrl')
    bf = p.box(620, 140, 210, 100, 'u_buf <b>ram_sdp</b><br>1024 x 32 (shared front buffer)<br>port mux: op_q == RMSNORM', 'mem')
    rf = p.box(620, 300, 210, 100, 'u_rms <b>rms_front</b><br>x, then g -&gt; y [32]<br>(page 18)', 'dp')
    sf = p.box(620, 450, 210, 100, 'u_swi <b>swi_front</b><br>h1, then h3 -&gt; g [32]<br>(page 18)', 'dp')
    mx = p.box(960, 330, 160, 160, 'actq input mux<br>op_q:<br>RMSNORM: y<br>SWIGLU: g<br>ACTQ: element', 'dp')
    aq = p.box(1200, 300, 220, 150, 'u_aq <b>actq_core</b><br>f = SWIGLU ? 16 : f_i<br>qmax = ACTQ ? qmax_i : 127<br>'
               'q [16] FIFO, m [17], e [10]<br>(page 18)', 'dp')
    am = p.box(960, 580, 200, 90, 'u_am <b>argmax_red</b><br>IDX_W 16, first maximum', 'dp')
    p.port(cl, 'start_i, op_i [2], n_i [17], f_i, qmax_i [16], ge_i, epsc_i', 't', 0.5, 'ctrl', length=40)
    p.port(cl, 'busy_o, done_o', 'l', 0.5, 'status', out=True, length=200)
    p.port(up, 'd_valid_i, d_data_i [64], d_last_i', 'l', 0.3, 'data', length=200)
    p.port(up, 'd_ready_o (pop), d_want_o', 'l', 0.75, 'ctrl', out=True, length=200)
    p.port(aq, 'q_valid_o, q_o [16] / q_ready_i', 'r', 0.3, 'data', out=True, length=230)
    p.port(aq, 'm_o [17], e_o [10], scl_valid_o', 'r', 0.75, 'data', out=True, length=230)
    p.port(am, 'am_idx_o [16], am_max_o [32]', 'r', 0.5, 'data', out=True, length=490)
    p.edge(cl, up, 'go, op_q, n_q', 'ctrl', s='b', t='t')
    p.edge(up, rf, 'e_data [32] (op RMSNORM)', 'data', s='r', t='l', sf=(350 - 320) / 170.0, tf=0.6)
    p.edge(up, sf, 'e_data (op SWIGLU)', 'data', s='r', t='l', sf=(470 - 320) / 170.0, tf=0.2)
    p.edge(up, mx, 'e_data (op ACTQ)', 'data', s='b', t='l', sf=0.5, tf=0.85, pts=[(405, 610), (920, 610), (920, 466)], lpos=0.6)
    p.edge(up, am, 'e_take, e_data (op ARGMAX), first, last', 'data', s='b', t='l', sf=0.2, tf=0.6, pts=[(336, 634)], lpos=0.5)
    p.edge(rf, bf, 'rb_* (x)', 'data', s='t', t='b', sf=0.3, tf=0.3, both=True)
    p.edge(sf, bf, 'sb_* (silu)', 'data', s='r', t='r', sf=0.2, tf=0.6, pts=[(860, 470), (860, 200)], both=True, lpos=0.6)
    p.edge(rf, mx, 'r_yv, r_y [32]', 'data', s='r', t='l', sf=(362 - 290) / 100.0, tf=(362 - 330) / 160.0)
    p.edge(sf, mx, 's_gv, s_g [32]', 'data', s='r', t='l', sf=0.6, tf=0.6, pts=[(900, 510), (900, 426)], lpos=-0.5)
    p.edge(mx, aq, 'a_vvalid, a_v [32]', 'data', s='r', t='l', sf=0.4, tf=0.45)
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 18 vec fronts
# ---------------------------------------------------------------------------
def vec_fronts():
    p = Page('18 vec fronts', 'rms_front, swi_front, actq_core: phases and datapath (internal)',
             src(['rtl/l1/rms_front.sv', 'rtl/l1/swi_front.sv', 'rtl/l1/actq_core.sv', 'rtl/l0/rsqrt_nr.sv', 'rtl/l0/udiv_seq.sv'],
                 'N_MAX 1024 (SS_W 40, U_W 41), LUT_PIPE 2, Q_DEPTH 8. Phases from the RTL state enums; boxes in a row are pipeline '
                 'stages or units of that module.'))

    def row(y, name, fsm_txt, items, h=100):
        p.group(230, y - 40, 1440, h + 70, name, align='left')
        f = p.box(250, y, 210, h, fsm_txt, 'ctrl')
        bs = [f]
        x = 510
        for t, k, w in items:
            bs.append(p.box(x, y, w, h, t, k))
            x += w + 45
        return bs

    r = row(130, 'rms_front (RMSNORM front, feeds actq_core)',
            'st_q: R_IDLE, R_P1 (x -&gt; buffer,<br>amax), R_K, R_P2, R_P2W,<br>R_U, R_RSQ, R_RSQW, R_SH,<br>R_P4, R_P4W, R_FIN',
            [('c1: u_xs rshr_sat 32 -&gt; 17<br>xs = clamp(rshr(x, k))<br>k = max(bitlen(amax) - 15, 0)', 'dp', 210),
             ('c2: m3_q [31] = xs x<br>(P2 ? xs : g)<br>(one 16 x 16 multiplier)', 'dp', 180),
             ('c3: P2 ss_q [40] += m3<br>P4 pr4_q [48] = m3 x rm', 'dp', 180),
             ('u = ss + rshr(epsc, 2k) [41]<br>u_rsq <b>rsqrt_nr</b> -&gt; rm [17],<br>re (CYCLES 15)<br>sh = ge + re - fy', 'dp', 210),
             ('c4: u_y rshr_sat 48 -&gt; 32<br>y = sat32(rshr(pr4, sh))<br>-&gt; y stream (c5)', 'dp', 190)])
    for i, lab in enumerate(['P2 / P4', 'xs', 'm3', 'ss -&gt; u', 'rm, sh']):
        p.edge(r[i], r[i + 1], lab, 'ctrl' if i == 0 else 'data')
    s = row(340, 'swi_front (SWIGLU front, feeds actq_core)',
            'st_q: W_IDLE, W_A (h1),<br>W_AW (silu pipeline drain),<br>W_B (h3), W_BW, W_FIN',
            [('A: u_sig <b>lut_lerp</b> SIGM<br>s = sigmoid(h1) [17]<br>(LUT_PIPE 2)', 'dp', 210),
             ('A: pa_q [50] = h1 x s<br>u_silu rshr_sat (16)<br>silu [32] -&gt; buffer', 'dp', 210),
             ('B: read silu[i], h3_q<br>pb_q [64] = silu x h3', 'dp', 210),
             ('B: clamp to 62 bits,<br>u_g rshr_sat (16) -&gt; sat32<br>g -&gt; g stream', 'dp', 220)])
    for i, lab in enumerate(['W_A / W_B', 's', 'silu (buffer)', 'pb_q']):
        p.edge(s[i], s[i + 1], lab, 'ctrl' if i == 0 else 'data')
    a = row(550, 'actq_core (quantizer of RMSNORM, SWIGLU, ACTQ)',
            'st_q: S_IDLE, S_LOAD (v -&gt; u_buf,<br>amax), S_SET0, S_SET1,<br>S_DIVM, S_DIVR, S_QUANT,<br>S_FIN',
            [('u_buf <b>ram_sdp</b><br>1024 x 32', 'mem', 140),
             ('SET0 / SET1: L = bitlen(amax),<br>e = 16 + lq - L,<br>u_num rshr_sat:<br>num = rshr(amax, -e)', 'dp', 200),
             ('u_div <b>udiv_seq</b> (41 / 17 / 25)<br>used twice: M = (num + qmax/2) / qmax,<br>R = (2^40 + M/2) / M', 'dp', 250),
             ('QUANT: prod_q = v x R,<br>u_q rshr_sat(40 - e) 57 -&gt; 17,<br>clamp +-qmax', 'dp', 210),
             ('u_qf <b>sync_fifo</b><br>8 x 16 (q)', 'mem', 130)], h=110)
    for i, lab in enumerate(['phases', 'amax', 'num', 'R, e', 'q']):
        p.edge(a[i], a[i + 1], lab, 'ctrl' if i == 0 else 'data')
    p.note(230, 760, 1440, 70,
           'Measured (vec.md 6.1): RMSNORM 4n + 87 = P1 n + P2 n + (drain 4, u 2, rsqrt 15, sh 1) + P4 n + y delay 5 + actq (SETUP 55 + QUANT n + 4); '
           'SWIGLU 3n + 67 = A n + (silu delay 4, AW 1) + B n + g delay 3 + actq; ACTQ 2n + 59: last input t, SET0 t + 1, SET1 t + 2, two 26-cycle '
           'divisions, first QUANT read t + 55, done t + n + 59.')
    p.legend(LEG_X, 90)
    return p


# ---------------------------------------------------------------------------
# 19 sw executor
# ---------------------------------------------------------------------------
def sw():
    p = Page('19 sw executor', 'System program (ARM): kernel calls of the golden forward pass -&gt; IP drivers',
             src(['fpga/sys/sw/sys_main.c', 'sbench.c', 'sx_exec.c', 'drv_com.c', 'drv_ga.c', 'drv_pi.c', 'drv_at.c', 'drv_ve.c',
                  'sysmem.c', 'hal.h', 'hal_xil.c', 'scfg.h', 'ipregs.h', 'model/src/fwd_h.c', 'docs/spec/system.md 2'], ''))
    mn = p.box(40, 100, 220, 90, '<b>sys_main.c</b><br>main(): BEGIN / END, BUILD,<br>PLAT, SYS lines, per model', 'ext')
    sb = p.box(40, 240, 220, 120, '<b>sbench.c</b><br>sbench_model(): runs E / T / P / K<br>(and W) for every (mask, opt)<br>'
               'of SYS_MASK_LIST<br>phook (lap probe), fwd()', 'ext')
    fw = p.box(40, 420, 220, 120, '<b>model/src/fwd_h.c</b><br>lm_h_forward_x(s, c, w, tok,<br>pos, hook, exec)<br>'
               'kernel call order (golden)<br>one kcall_t per kernel', 'dp')
    sm = p.box(40, 600, 220, 120, '<b>sysmem.c</b><br>sys_detect: slot ID / CONFIG<br>sx_init: row records (rrec_pack),<br>'
               'bank base, LDW (pi_ldw_all)<br>sx_kv_sync (warm start)', 'ext')
    p.group(330, 90, 560, 650, 'sx_exec(user, kcall_t) (k_exec_fn of the executor)', align='left')
    ca = p.box(360, 140, 240, 110, 'cat_of: category sk and mask bit<br>MB_G q k v o w1 w3 w2, MB_C cls,<br>MB_A attn, MB_R, MB_S,<br>'
               'MB_QH (n = hs), MB_QA (n = D), MB_M', 'ctrl')
    br = p.box(640, 140, 220, 110, 'barrier<br>pending ATTN (at_n) or PIM<br>(pi_n) batch runs first if the<br>'
               'call cannot join (joins())', 'ctrl')
    gd = p.box(360, 300, 240, 110, 'mask bit on? IP alive (ip_on)?<br>guard(): IP limits<br>(n &lt;= NMAX, hs, T, kb / vb, ...)<br>'
               'fail -&gt; fallback fb++ (must stay 0)', 'ctrl')
    ar = p.box(640, 300, 220, 110, 'arm_exec: k_exec on the ARM<br>producer flush of its output<br>(mask != 0)', 'ext')
    ip = p.box(360, 460, 500, 120, 'IP call<br>G / C: ga_call (build A) or pim_gemv (build P, PIM_BATCH, WRGB_SKIP)<br>'
               'A: attn_call (DEFER_AT: one ATTN op per layer; BRAM KV: KVW first)<br>R / S / QH / QA / M: vec_call<br>'
               'consumer invalidate of outputs the ARM reads later', 'ctrl')
    xg = p.box(360, 620, 500, 90, 'x generation xgen (writes_a8: RMSNORM, SWIGLU, ACTQ to a8)<br>run K: k_exec of every IP call on shadow outputs, '
               'compare<br>run P: time split arm / pl / mv / call (KSPLIT)', 'ctrl')
    p.group(950, 90, 420, 470, 'drivers', align='left')
    dg = p.box(980, 130, 360, 60, '<b>drv_ga.c</b> ga_gemv: W/X/Y_ADDR, ROWS, N, XM, EXP, FLAGS', 'bus')
    dp_ = p.box(980, 210, 360, 60, '<b>drv_pi.c</b> pi_push (CMD0..3, CMD_PUSH), pi_run, pi_ldw_all', 'bus')
    da = p.box(980, 290, 360, 60, '<b>drv_at.c</b> at_kvw (op 2), at_attn (op 1): flush q records,<br>Q/O/P/K/V/KS/VS_ADDR, T, HS, FMT, HEAD, LAYER, SEQ', 'bus')
    dv = p.box(980, 370, 360, 60, '<b>drv_ve.c</b> ve_call: IN0/IN1/OUT/SCL, N, FMT, EXP, EPSC', 'bus')
    dc = p.box(980, 450, 360, 90, '<b>drv_com.c</b> dw(): shadowed register writes<br>drv_go(): hal_dsb, CTRL = op &lt;&lt; 4 | 1, poll STATUS<br>'
               'timeout -&gt; IPERR, flush_all; ERR W1C; CYCLES, RD/WR_STALL', 'bus')
    hl = p.box(980, 600, 360, 120, '<b>hal.h</b>: hal_rd / hal_wr(slot, off), hal_flush, hal_inval,<br>hal_flush_all, hal_dsb, hal_pa, hal_arena<br>'
               'hal_xil.c (board: Xil_DCacheFlushRange / InvalidateRange)<br>fpga/sys/test/hal_host.c (C IP models + cache model)<br>'
               'tb/sys_top/hal_dpi.c (RTL system TB)', 'bus')
    gp = p.box(1440, 540, 230, 110, 'M_AXI_GP0 -&gt; u_xbar<br>SYS_BASE 0x43C0_0000<br>+ slot x 4 KiB + offset<br>(SLOT_GA 0, PI 1, AT 2, VE 3)', 'ext')
    dd = p.box(1440, 670, 230, 80, 'DDR arena (0x1800_0000 ..): golden<br>buffers, row records, q records;<br>IPs read / write through HP0..3', 'mem')
    p.edge(mn, sb, 'per model', 'ctrl', s='b', t='t')
    p.edge(sb, fw, 'per position, per run', 'ctrl', s='b', t='t')
    p.edge(fw, ca, 'exec(kcall_t)', 'ctrl', s='r', t='l', sf=0.3, tf=0.5, pts=[(300, 456), (300, 195)])
    p.edge(mn, sm, 'sys_detect', 'ctrl', s='l', t='l', sf=0.5, tf=0.3, pts=[(20, 145), (20, 636)])
    p.edge(sb, sm, 'sx_init', 'ctrl', s='l', t='l', sf=0.7, tf=0.7, pts=[(30, 324), (30, 684)], lpos=0.6)
    p.edge(ca, br, 'kcall', 'ctrl')
    p.edge(br, gd, 'after barrier', 'ctrl', s='b', t='t', sf=0.3, tf=0.8, pts=[(706, 275), (552, 275)])
    p.edge(gd, ar, 'bit off / guard fails', 'ctrl')
    p.edge(gd, ip, 'IP', 'ctrl', s='b', t='t', sf=0.5, tf=0.24)
    p.edge(ip, xg, 'next call', 'ctrl', s='b', t='t')
    p.edge(ip, dg, 'G / C (A)', 'ctrl', s='r', t='l', sf=0.2, tf=0.5, pts=[(920, 484), (920, 160)], lpos=0.7)
    p.edge(ip, dp_, 'G / C (P)', 'ctrl', s='r', t='l', sf=0.2, tf=0.5, pts=[(920, 484), (920, 240)], lpos=0.7)
    p.edge(ip, da, 'A', 'ctrl', s='r', t='l', sf=0.2, tf=0.5, pts=[(920, 484), (920, 320)], lpos=0.7)
    p.edge(ip, dv, 'vec bits', 'ctrl', s='r', t='l', sf=0.2, tf=0.5, pts=[(920, 484), (920, 400)], lpos=0.7)
    p.edge(dg, dc, 'dw, drv_go<br>(every driver)', 'ctrl', s='r', t='r', sf=0.5, tf=0.3, pts=[(1360, 160), (1360, 477)], lpos=0.9)
    p.edge(dc, hl, 'hal_wr / hal_rd', 'ctrl', s='b', t='t')
    p.edge(hl, gp, 'register access', 'data', s='r', t='l', sf=(606 - 600) / 120.0, tf=(606 - 540) / 110.0, both=True)
    p.edge(hl, dd, 'flush / invalidate', 'data', s='r', t='l', sf=(706 - 600) / 120.0, tf=(706 - 670) / 80.0)
    p.note(40, 760, 1630, 90,
           '<b>Cache rules</b> (no ACP; system.md 2.2): 1 full Xil_DCacheFlush at run start and after init. 2 producer flush: an ARM kernel output is '
           'flushed right after it runs (mask != 0); q records too. 3 consumer invalidate: an IP output that the ARM reads later in the run is '
           'invalidated after the call. 4 no flush of IP output ranges before a start (OPT_COH_STRICT checks it). 5 dsb before the CTRL write. '
           'Options (scfg.h): OPT_DEFER_AT, OPT_PIM_BATCH, OPT_WRGB_SKIP, OPT_FUSE_AM (cls + argmax in gemv_acc), OPT_COH_STRICT.')
    p.legend(LEG_X, 90)
    return p


PAGES = [system, systops, xbar, frame, engines, gemv_acc_top, gemv_core, pim_top, pim_core, pim_ctrl, pim_bank,
         attn_top, attn_core, attn_leaves, kv_source, vec_top, vec_core, vec_fronts, sw]

if __name__ == '__main__':
    write(sys.argv[1], [f() for f in PAGES])
