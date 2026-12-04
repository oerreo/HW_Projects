#!/usr/bin/env python3
"""Example spec for hw-arch-drawio: a generic accelerator with a DDR batch interface.

  python3 example_arch.py <out.drawio>

Copy this file to <project>/docs/diagrams/gen/arch.py and replace the content.
Page 1 = whole design, page 2.. = one page per module (its internal process).
"""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'scripts'))
from drawio_arch import Page, write  # noqa: E402


def top():
    p = Page('1 top', 'acc_top: architecture', 'Source: rtl/acc_top.sv @ &lt;commit&gt;. Widths from RTL parameters.')
    ps = p.box(40, 135, 120, 80, 'PS (ARM)<br>driver', 'ext')
    ddr = p.box(40, 330, 120, 90, 'DDR', 'mem')
    g = p.group(240, 80, 760, 400, 'acc_top')
    csr = p.box(280, 140, 130, 70, 'csr<br>(AXI4-Lite)', 'bus')
    ctl = p.box(480, 140, 130, 70, 'ctrl<br>call FSM', 'ctrl')
    rd = p.box(280, 340, 130, 70, 'rd_eng<br>(AXI4 read)', 'bus')
    core = p.box(480, 340, 130, 70, 'core<br>datapath', 'dp')
    buf = p.box(680, 230, 110, 80, 'line buffer<br>1024 x 16', 'mem')
    wr = p.box(830, 340, 130, 70, 'wr_eng<br>(AXI4 write)', 'bus')
    p.edge(ps, csr, 's_axil', 'ctrl', both=True)
    p.edge(csr, ctl, 'start, cfg', 'ctrl')
    p.edge(ctl, csr, 'done, err', 'status', s='b', t='b', sf=0.3, tf=0.7, pts=[(519, 250), (371, 250)])
    p.edge(ddr, rd, 'm_axi R [64]', 'data')
    p.edge(rd, core, 'in [64]', 'data')
    p.edge(core, wr, 'out [64]', 'data')
    p.edge(core, buf, 'wdata [16]', 'data', s='t', t='l', sf=0.7)
    p.edge(buf, core, 'rdata [16]', 'data', s='b', t='t', tf=0.9, pts=[(735, 325), (597, 325)])
    p.edge(ctl, core, 'run, mode', 'ctrl', s='b', t='t', sf=0.5, tf=0.3)
    p.edge(wr, ddr, 'm_axi W [64]', 'data', s='b', t='b', pts=[(895, 450), (100, 450)])
    p.port(g, 'clk, rst_n', 't', 0.1, 'ctrl')
    p.port(g, 'irq', 'r', 0.2, 'status', out=True)
    p.legend(1060, 80)
    return p


def core_page():
    p = Page('2 core', 'core: internal process', 'One beat in, one beat out, latency 3.')
    g = p.group(160, 80, 720, 260, 'core')
    a = p.box(200, 150, 120, 70, 'unpack<br>4 x 16 bit', 'dp')
    b = p.box(380, 150, 120, 70, 'filter<br>(3 taps)', 'dp')
    c = p.box(560, 150, 120, 70, 'saturate<br>round', 'dp')
    d = p.box(720, 150, 120, 70, 'pack', 'dp')
    v = p.box(380, 260, 120, 50, 'valid pipe [3]', 'ctrl')
    p.edge(a, b, 's0 [4x16]', 'data')
    p.edge(b, c, 's1 [4x20]', 'data')
    p.edge(c, d, 's2 [4x16]', 'data')
    p.edge(v, b, 'en', 'ctrl', s='t', t='b')
    p.port(a, 'in_data_i [64]', 'l', 0.4, 'data', length=130)
    p.port(v, 'in_valid_i', 'l', None, 'ctrl', length=310)
    p.port(d, 'out_data_o [64]', 'r', 0.4, 'data', out=True, length=130)
    p.port(v, 'out_valid_o', 'r', None, 'ctrl', out=True, length=470)
    p.legend(1120, 80)
    return p


if __name__ == '__main__':
    write(sys.argv[1], [top(), core_page()])
