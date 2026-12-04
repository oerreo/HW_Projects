#!/usr/bin/env python3
"""pqc-ntt-ip pipeline diagram spec (hls-pipeline-drawio method, drawio_pipe library).

  python3 pipe.py <out.drawio>        (from docs/diagrams/gen: python3 pipe.py ../pipeline.drawio)

Pages:
  1 block       block level: AXI paths, ntt_core datapath, op sequence of a polynomial multiply
  2 function    function level: NTT / INTT butterfly, BASEMUL 5 / 7 op programs, mod_mul, LOAD / UNLOAD, AXI
  3 cycle RTL   cycle level of the hand RTL (one cell = one clock, 3 consecutive iterations offset by II)
  4 cycle HLS   cycle level of the Catapult HLS mod_mul CCORE builds (c-steps from schedule.gnt)

Sources (commit below):
  timing of every RTL action: rtl/l2/ntt_ctrl.sv header (I, E = I + RAM_LAT, W = E + BFU_LATENCY), rtl/l1/bfu.sv,
  rtl/l0/mod_mul.sv, rtl/l0/mod_red_*.sv, rtl/l4/axil_slave.sv, rtl/l4/pqc_ntt_csr.sv
  measured op cycles: docs/spec/arch.md "L2 results" / "L3 results", docs/spec/l4_axi.md "L4 results"
  HLS: hls/l0/out/<top>/cycle.rpt (latency, throughput) and hls/l0/run/<top>/.../schedule.gnt (c-step of
  each operator; run/ is a local Catapult project directory, not committed)
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', '..', '..', '..', '..', '.claude', 'skills', 'hw-arch-drawio', 'scripts'))
from drawio_pipe import BH, BW, GX, LW, ROWGAP, Page, write  # noqa: E402

COMMIT = '0ac9403'


def head(p, title, note):
    p.text(20, 10, 2000, 26, title, fs=16, bold=True)
    p.text(20, 38, 2200, 20, note, fs=11)


def legend(p, x, y, items):
    p.text(x, y, 200, 18, 'Colors', fs=11, bold=True)
    for i, (col, name) in enumerate(items):
        p.rect(x, y + 22 + i * 30, 110, 26, name, col, fs=9)


# ---------------------------------------------------------------------------
# 1 block
# ---------------------------------------------------------------------------
def block():
    p = Page('1 block')
    head(p, 'pqc_ntt_axi_top: pipeline, block level',
         'Source: rtl/l4/*.sv, rtl/l3/ntt_core.sv, rtl/l2/ntt_ctrl.sv, docs/spec/arch.md, docs/spec/l4_axi.md @ %s. '
         'Colors = block kind (hw-arch-drawio). Cycle counts: CYCLES register / simulation, start acceptance to done.'
         % COMMIT)
    y = 80
    p.row(20, y, 'AXI DIN write<br>(LOAD data)', [
        ('axil_slave<br>AW + W capture', 'bus'), ('pqc_ntt_csr<br>decode, din_hs<br>= s_valid', 'bus'),
        ('ntt_ctrl<br>S_LOAD, s_ready', 'ctrl'), ('coef_ram<br>bank_i [cnt] write', 'mem'),
        ('axil_slave<br>B response', 'bus')], 'bus', label_col='ext')
    y += BH + ROWGAP
    p.row(20, y, 'AXI DOUT read<br>(UNLOAD data)', [
        ('axil_slave<br>AR capture', 'bus'), ('pqc_ntt_csr<br>decode, dout_hs<br>= m_ready (pop)', 'bus'),
        ('ntt_ctrl<br>S_UNLOAD read-ahead', 'ctrl'), ('coef_ram<br>rdata_a of bank_i<br>(held while stalled)', 'mem'),
        ('axil_slave<br>rdata_q, R response', 'bus')], 'bus', label_col='ext')
    y += BH + ROWGAP
    p.row(20, y, 'ntt_core<br>NTT / INTT /<br>BASEMUL', [
        ('ntt_ctrl<br>issue (I): addresses,<br>zeta / gamma / K2', 'ctrl'),
        (['coef_ram bank rb: a, b', 'zeta_rom: z'], 'mem'),
        ('glue<br>a / b / z muxes,<br>A0..B1, R0, R1', 'dp'),
        ('bfu<br>CT / GS, 1 mod_mul<br>(E .. E + L)', 'dp'),
        (['coef_ram write (W)', 'or R0 / R1 load'], 'mem')], 'dp', label_col='ctrl')
    y += BH + ROWGAP
    p.text(20, y, 1600, 20, 'Op sequence of one polynomial product when one operand is already in the NTT domain '
           '(arch.md "polynomial product order"), BARRETT / SHIFTADD and MONT12 / K2RED, bfu LATENCY L = 0', fs=11,
           bold=True)
    y += 26
    p.row(20, y, 'ops (L = 0)', [
        ('LOAD bank0<br>257 cycles', 'bus'), ('NTT bank0<br>-&gt; bank1<br>904 cycles', 'dp'),
        ('LOAD bank0<br>257 cycles', 'bus'), ('BASEMUL<br>bank0 x bank1<br>643 (5 ops) / 899 (7 ops)', 'dp'),
        ('INTT bank0<br>-&gt; bank1<br>904 cycles', 'dp'), ('UNLOAD bank1<br>258 cycles', 'bus')], 'dp',
        label_col='ext')
    y += BH + 16
    p.text(20, y, 1600, 60, 'NTT / INTT = 897 + 7 (1 + L), BASEMUL = 128 n (L + 1) + 3 (n = 5 or 7), LOAD 257, UNLOAD 258 '
           'without stall: measured in simulation for every configuration (arch.md "L2 results", "L3 results"); L = 0 '
           'values also measured by the CYCLES register in the L4 TB (l4_axi.md). On the board LOAD / UNLOAD take as long '
           'as the PS needs for 256 AXI accesses.', fs=10)
    legend(p, 1450, 80, [('ext', 'row label / external'), ('bus', 'bus / interface'), ('ctrl', 'control'),
                         ('dp', 'datapath'), ('mem', 'memory')])
    return p


# ---------------------------------------------------------------------------
# 2 function
# ---------------------------------------------------------------------------
def function():
    p = Page('2 function')
    head(p, 'pqc_ntt_axi_top: pipeline, function level (steps of one iteration)',
         'Source: rtl/l2/ntt_ctrl.sv (schedule, basemul program bm_op), rtl/l1/bfu.sv, rtl/l0/mod_mul.sv, rtl/l4/axil_slave.sv '
         '@ %s. Parallel slices = same step done in parallel. S = multiplier scale of ALGO (1, 2^-12, 1, 169).' % COMMIT)
    y = 80
    rows = [
        ('NTT butterfly<br>(CT, layer l)', 'dp', [
            ('step s:<br>addr0 = s with 0 at log2 len<br>addr1 = addr0 | len', 'ctrl'),
            (['read bank rb A: a', 'read bank rb B: b', 'zeta_rom: zeta * S^-1'], 'mem'),
            't = mul(b, z)<br>= b zeta mod q',
            ['x = a + t', 'y = a - t'],
            (['write bank ~rb A: x', 'write bank ~rb B: y'], 'mem')]),
        ('INTT butterfly<br>(GS, layer l)', 'dp', [
            ('step s:<br>same addresses,<br>zeta index 127 down', 'ctrl'),
            (['read bank rb A: a', 'read bank rb B: b', 'zeta_rom: zeta * S^-1'], 'mem'),
            ['s = a + b', 'd = b - a'],
            'm = mul(d, z)',
            ['x = s / 2', 'y = m / 2'],
            (['write bank ~rb A: x', 'write bank ~rb B: y'], 'mem')]),
        ('BASEMUL pair i<br>S = 1, 5 ops<br>(BARRETT,<br>SHIFTADD)', 'dp', [
            (['bank0 2i, 2i+1: A0, A1', 'bank1 2i, 2i+1: B0, B1'], 'mem'),
            't = CT(0, a1, b1)<br>-&gt; R0',
            'p = CT(0, t, gamma)<br>-&gt; R0',
            'c0 = CT(p, a0, b0)<br>-&gt; bank0 [2i]',
            'u = CT(0, a0, b1)<br>-&gt; R0',
            'c1 = CT(u, a1, b0)<br>-&gt; bank0 [2i+1]']),
        ('BASEMUL pair i<br>S != 1, 7 ops<br>(MONT12,<br>K2RED)', 'dp', [
            (['bank0 2i, 2i+1: A0, A1', 'bank1 2i, 2i+1: B0, B1'], 'mem'),
            't = CT(0, a1, b1)<br>-&gt; R0',
            'p = CT(0, t, gamma2)<br>-&gt; R0',
            'v = CT(0, a0, b0)<br>-&gt; R1',
            'c0 = CT(p, v, K2)<br>-&gt; bank0 [2i]',
            'u = CT(0, a0, b1)<br>-&gt; R0',
            'w = CT(u, a1, b0)<br>-&gt; R0',
            'c1 = CT(0, w, K2)<br>-&gt; bank0 [2i+1]']),
        ('mod_mul<br>(inside bfu)', 'dp', [
            'prod = u * z<br>12 x 12 -&gt; 24',
            'MUL_REG<br>(0..1)',
            'mod_red stage A<br>(ALGO: quotient /<br>first folds / K-RED 1)',
            'mid reg<br>(RED_PIPE = 2)',
            'mod_red stage B<br>(correction,<br>final select)',
            'out reg<br>(RED_PIPE &gt;= 1)']),
        ('LOAD word k', 'mem', [
            ('S_LOAD: s_ready = 1,<br>handshake s_valid &amp;&amp; s_ready', 'ctrl'),
            ('write bank_i [k], port A<br>(wdata_a = s_data_i)', 'mem')]),
        ('UNLOAD word k', 'mem', [
            ('ul_rd: read bank_i [k]<br>(stage empty or m_ready)', 'mem'),
            ('m_valid = 1,<br>m_data = rdata_a', 'ctrl'),
            ('m_ready: pop,<br>next read same cycle', 'ctrl')]),
        ('AXI access<br>(axil_slave +<br>pqc_ntt_csr)', 'bus', [
            'AW + W or AR<br>handshake (c)',
            ('wr_en / rd_en (c+1):<br>CSR action,<br>DIN / DOUT handshake', 'ctrl'),
            'BVALID / RVALID<br>(c+2), held until<br>BREADY / RREADY']),
    ]
    for label, col, items in rows:
        p.row(20, y, label, items, col, label_col='ext')
        y += BH + ROWGAP
    p.text(20, y, 1700, 40, 'CT(a, b, z) = bfu CT mode x output = a + b z S. gamma2 = gamma S^-2, K2 = S^-2 (zeta_rom). '
           'BASEMUL ops issue every SLOT = L + 1 cycles; the next pair is read before its op 0, so a pair takes n (L + 1) '
           'cycles. mod_red stage contents per ALGO: architecture.drawio pages 9..12.', fs=10)
    legend(p, 1800, 80, [('ext', 'row label'), ('bus', 'bus / interface'), ('ctrl', 'control step'),
                         ('dp', 'datapath (bfu)'), ('mem', 'memory access')])
    return p


# ---------------------------------------------------------------------------
# 3 cycle (hand RTL)
# ---------------------------------------------------------------------------
def cycle_rtl():
    p = Page('3 cycle RTL')
    head(p, 'pqc_ntt_axi_top: pipeline, cycle level (hand RTL; one cell = one clock)',
         'Source: rtl/l2/ntt_ctrl.sv header timing (I = issue, E = I + RAM_LAT, W = E + BFU_LATENCY; RAM_LAT = 1), '
         'rtl/l1/bfu.sv, rtl/l0/mod_mul.sv, rtl/l4/axil_slave.sv @ %s. ROM_OUT_REG = 1 (ROM read issued with the RAM read). '
         'White = RAM / ROM / stream access, gray = handshake only.' % COMMIT)
    y = 80
    y = p.cycle_section(
        20, y, 'NTT / INTT butterfly stream, L = 0 (PRE_REG = MUL_REG = RED_PIPE = OUT_REG = 0, default): II = 1, '
        'depth 2',
        'c0 = I: read addr0 / addr1 of bank rb (ports A, B) and zeta_rom. c1 = E = W: bfu (pre, mod_mul, post, all '
        'combinational) and RAM write of x / y to bank ~rb at the end of the cycle.',
        [('I: RAM read rb [addr0], [addr1],<br>ROM read zeta', 'io'),
         ('E = W: bfu CT / GS (comb.)<br>write ~rb [addr0], [addr1]', 'calc')],
        'dp', ii=1, iter_names=['butterfly s', 'butterfly s+1', 'butterfly s+2'])
    y = p.cycle_section(
        20, y, 'NTT / INTT butterfly stream, L = 5 (PRE_REG = MUL_REG = OUT_REG = 1, RED_PIPE = 2, the parameter '
        'maximum): II = 1, depth 7',
        'Each cell ends in the register named last. Stage contents of mod_red per ALGO: architecture.drawio pages '
        '9..12. NTT / INTT op = 897 + 7 (1 + L) cycles = 939 for L = 5 [calc, arch.md formula].',
        [('I: RAM read rb,<br>ROM read zeta', 'io'),
         ('E: pre (GS s, d)<br>-&gt; PRE_REG', 'calc'),
         ('12 x 12 multiply<br>-&gt; MUL_REG', 'calc'),
         ('mod_red stage A<br>-&gt; mid reg', 'calc'),
         ('mod_red stage B<br>-&gt; red. out reg', 'calc'),
         ('post (CT add / sub,<br>GS half) -&gt; OUT_REG', 'calc'),
         ('W: write ~rb<br>[addr0], [addr1]', 'io')],
        'dp', ii=1, iter_names=['butterfly s', 'butterfly s+1', 'butterfly s+2'])
    y = p.cycle_section(
        20, y, 'Layer boundary, L = 0: the first read of layer l+1 is issued in the cycle after the last write of layer l '
        '(S_XGAP waits D_WB = RAM_LAT + L = 1 issue cycle)',
        'Layer l+1 reads the bank that layer l wrote, so no read sees a stale word. 7 layers x 128 butterflies + '
        'gaps: NTT / INTT = 904 cycles for L = 0 (measured, CYCLES).',
        [('I: RAM read rb,<br>ROM read zeta', 'io'),
         ('E = W: bfu,<br>write ~rb', 'calc')],
        'dp', ii=2, iters=2, iter_names=['layer l, s = 127', 'layer l+1, s = 0'])
    y = p.cycle_section(
        20, y, 'BASEMUL ops, L = 0: SLOT = L + 1 = 1, so II = 1 between ops (5-op program shown, ops 0..2 of pair i)',
        'Op k+1 executes in the cycle after the W cycle of op k and reads R0 loaded there. Operands A0..B1 were '
        'loaded in E of the pair read (S_BMRD or the read before op 0). Pair period n (L + 1) = 5 cycles; BASEMUL = '
        '643 (5 ops) / 899 (7 ops) cycles for L = 0 (measured).',
        [('I: op issue (ROM gamma /<br>K2 read if z = ROM)', 'io'),
         ('E = W: bfu CT, x_o -&gt;<br>R0 / R1 or bank0 [2i(+1)]', 'calc')],
        'dp', ii=1, iter_names=['op 0: t = a1 b1', 'op 1: p = t gamma', 'op 2: c0 = p + a0 b0'])
    y = p.cycle_section(
        20, y, 'BASEMUL ops, L = 1 (for example OUT_REG = 1): SLOT = 2, so II = 2 between ops',
        'The bfu result of op k is in R0 at the end of its W cycle; op k+1 executes in the next cycle. Pair period '
        'n (L + 1) = 10 (5 ops) or 14 (7 ops) cycles [calc, ntt_ctrl.sv].',
        [('I: op issue<br>(ROM read)', 'io'),
         ('E: bfu CT<br>-&gt; OUT_REG', 'calc'),
         ('W: x_o -&gt; R0 / R1<br>or bank0', 'io')],
        'dp', ii=2, iter_names=['op 0', 'op 1', 'op 2'])
    y = p.cycle_section(
        20, y, 'UNLOAD stream without backpressure (m_ready = 1): II = 1',
        'ul_rd issues the next read when words remain and the RAM output stage is empty or being emptied '
        '(m_ready_i -&gt; ram_en_a combinational path). With m_ready = 0 no read is issued and the RAM holds m_data.',
        [('ul_rd: RAM read<br>bank_i [k]', 'io'), ('m_valid = 1, m_data =<br>rdata_a; handshake', 'io')],
        'mem', ii=1, iter_names=['word k', 'word k+1', 'word k+2'])
    y = p.cycle_section(
        20, y, 'AXI4-Lite DIN write through axil_slave and pqc_ntt_csr (master keeps AWVALID / WVALID, BREADY = 1): II = 2',
        'The next AW / W pair is captured in the cycle after the write (buffers freed by wr_en); a master that waits '
        'for each B response gets one write every 3 cycles. DOUT reads have the same shape (AR, rd_en with m_ready '
        'pop, RVALID).',
        [('AW + W handshake<br>(aw_hs, w_hs)', 'hs'), ('wr_en: CSR decode,<br>s_valid -&gt; RAM write', 'io'),
         ('BVALID = 1<br>(B handshake)', 'hs')],
        'bus', ii=2, iter_names=['DIN write k', 'DIN write k+1', 'DIN write k+2'])
    return p


# ---------------------------------------------------------------------------
# 4 cycle (Catapult HLS L0 builds)
# ---------------------------------------------------------------------------
def cycle_hls():
    p = Page('4 cycle HLS')
    head(p, 'mod_mul Catapult HLS builds (CCORE): pipeline, cycle level',
         'Source: hls/l0/out/mod_mul_&lt;algo&gt;_&lt;lib&gt;_p2/cycle.rpt (latency 2, throughput 1) and the c-step (LOC) of each '
         'operator in hls/l0/run/mod_mul_&lt;algo&gt;_&lt;lib&gt;_p2/.../schedule.gnt (local run, not committed), hls/l0/README.md '
         '@ %s. Cell cN = Catapult c-step N+1. Catapult estimates, not synthesis.' % COMMIT)
    y = 80
    y = p.cycle_section(
        20, y, 'fpga (mgc_Xilinx-ZYNQ-1_beh, xc7z020, clock 40 ns), cfg p2, all four ALGO: II = 1, latency 2',
        'All operators are in c-step 1; c-step 2 holds only the output write (p2 adds an output register to p1). '
        'Same for BARRETT, MONT12, SHIFTADD, K2RED.',
        [('mul12x12 +<br>&lt;algo&gt;_reduce (all ops)', 'calc'), ('p io_write<br>(output register)', 'io')],
        'dp', ii=1, iter_names=['input k', 'input k+1', 'input k+2'])
    secs = [
        ('BARRETT', [('mul12x12, xm = x * M,<br>qq_lo (part)', 'calc'), ('qq_lo (rest), r, d,<br>mux, p io_write', 'io')]),
        ('MONT12', [('mul12x12, xl_qinv,<br>t, tq', 'calc'), ('d, mux,<br>p io_write', 'io')]),
        ('SHIFTADD', [('mul12x12, folds<br>&lt;24,22&gt; &lt;22,20&gt; &lt;20,17&gt;', 'calc'),
                      ('folds &lt;17,15&gt; &lt;15,14&gt;,<br>d1, d2, select, p io_write', 'io')]),
        ('K2RED', [('mul12x12, r1, r2,<br>p / d, select', 'calc'), ('p io_write<br>(output register)', 'io')]),
    ]
    for name, steps in secs:
        y = p.cycle_section(
            20, y, 'asic (nangate-45nm_beh, clock 6 ns), cfg p2, %s: II = 1, latency 2' % name,
            'Operator names are the scopes of hls/l0/include/mlkem_red_hls.h (mlkem_hls::*).',
            steps, 'dp', ii=1, iter_names=['input k', 'input k+1', 'input k+2'])
    p.text(20, y, 1500, 40, 'hand RTL comparison point: mod_mul LATENCY = MUL_REG + RED_PIPE with explicit cut points '
           '(architecture.drawio page 8). The HLS adapters (hls/l0/wrap) keep the ports and add the valid_o delay line.',
           fs=10)
    return p


if __name__ == '__main__':
    write(sys.argv[1], [block(), function(), cycle_rtl(), cycle_hls()])
