#!/usr/bin/env python3
"""nand-ecc-subsystem pipeline diagram spec (hls-pipeline-drawio method, drawio_pipe library).

  python3 pipe.py <out.drawio>        (from docs/diagrams: python3 gen/pipe.py pipeline.drawio)

Pages:
  1 block           data flow encode -> channel (ARM C now, IP5 plan) -> LLR generation (IP2) -> decode (IP1), the IP of
                    each step, data sizes per codeword, calculated and measured cycles per codeword
  2 function        one ldpc_dec_top DECODE call, one codeword inside ldpc_dec_core, one ldpc_enc_top ENCODE call,
                    one llr_gen beat, step by step
  3 cycle core      ldpc_dec_core read path (block column, II 1), write path (II 1), unit result, ET decision
  4 cycle schedule  one steady iteration of the m128 decoder: layer read / write intervals parsed from
                    docs/spec/ip1sched.txt (ip1calc.py model output), and the codeword period 276 N + 40
  5 cycle IO        llr_load column (LPB 16), out_pack column (P = Z), ldpc_enc_core column and codeword period

Sources (commit below): RTL files named on each page; the stage of every operation is read from the RTL (dec_ctrl
pipeline offsets, cnu_lane / vnu_lane registers, et_unit stages, llr_load write stage, out_pack read / pack / output
registers, ldpc_enc_core column register and enc_acc groups). Cycle numbers are only those written in the specs, with
their kind: [calc] (formula or ip1calc.py model, docs/spec/ip1_arch.md 6.3, 6.5, ip2_arch.md 4, ip3_arch.md 4.3) and
[measured] (Questa runs recorded in ip1_arch.md 6.8, 8.6 and ip3_arch.md 4.3, 4.4; AXI memory model latency 1, no stall;
not board values). No synthesis numbers.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', '..', '..', '..', '..', '.claude', 'skills', 'hw-arch-drawio', 'scripts'))
from drawio_pipe import BH, ROWGAP, Page, write  # noqa: E402

COMMIT = 'e76caf3'
SCHED = os.path.join(HERE, '..', '..', 'spec', 'ip1sched.txt')


def legend(p, x, y, items, title='Colors'):
    p.text(x, y, 220, 18, title, fs=11, bold=True)
    for i, (col, name) in enumerate(items):
        p.rect(x, y + 22 + i * 30, 150, 26, name, col, fs=9)


# ---------------------------------------------------------------------------
# 1 block
# ---------------------------------------------------------------------------
def block():
    p = Page('1 block', 'Codeword data flow: encode -&gt; channel -&gt; LLR generation -&gt; decode (block level)',
             'Source: rtl/l3/ldpc_enc_top.sv, ldpc_dec_top.sv, rtl/l1/llr_gen.sv, llr_load.sv, out_pack.sv, rtl/l2/*_core.sv, '
             'docs/spec/ip1_arch.md 6.5, 8.3, 8.6, ip2_arch.md 1, 2, ip3_arch.md 4 @ %s. Code m128 (N 9216, K 8192), P = Z = 128. '
             'Colors = where the step runs.' % COMMIT)
    y = 80
    p.row(20, y, 'DDR batch<br>(now)', [
        ('info bits<br>K = 8192<br>1024 B / cw', 'mem'),
        ('IP3 ldpc_enc_top<br>encode<br>146 cycles / cw<br>[calc = measured]', 'c1'),
        ('codeword image<br>N = 9216 bit<br>OB = 1152 B / cw', 'mem'),
        ('ARM (C model)<br>channel, sensing,<br>LLR or index<br>image', 'ext'),
        ('input image<br>fmt 0: 9216 B<br>fmt 1: 4608 B<br>fmt 2: 7376 B / cw', 'mem'),
        ('IP2 llr_gen<br>unpack + LUT<br>+ gearbox<br>-&gt; 16 int8 lanes', 'c2'),
        ('IP1 llr_load<br>sat to W_CH 6,<br>column words<br>[P*W_CH = 768]', 'c3'),
        ('IP1 ldpc_dec_core<br>layered min-sum,<br>ET-A / ET-B', 'c3'),
        ('IP1 out_pack<br>hard image<br>1152 / 1024 B<br>+ status 8 B / cw', 'c3')], 'io', label_col='io')
    y += BH + ROWGAP
    p.row(20, y, 'FER loop<br>(plan, IP5)', [
        ('data PRNG<br>(plan)', 'ext'), ('ldpc_enc_core<br>stream<br>64-bit beats', 'c1'),
        ('chan_emu (IP5)<br>xoshiro128** +<br>inverse CDF<br>(plan)', 'ext'),
        ('llr_gen<br>(fmt 2 grid<br>region q)', 'c2'), ('ldpc_dec_core', 'c3'), ('compare and<br>counters<br>(plan)', 'ext')],
        'io', label_col='io')
    y += BH + ROWGAP
    p.row(20, y, 'cycles / cw<br>(m128, 100 MHz<br>clock assumed)', [
        ('encoder core period<br>KB G + RG + NPB<br>= 128 + 2 + 16 = 146<br>[calc = measured]', 'c1'),
        ('enc top NCW 64<br>CYCLES 9,372<br>interval 146.00<br>[measured]', 'c1'),
        ('input limit<br>(1 beat / cycle)<br>fmt 0 / 1 / 2:<br>1152 / 576 / 922 [calc]', 'c2'),
        ('decoder: ET stop at N<br>276 N + 40<br>limit N: 276 N<br>[calc, model]', 'c3'),
        ('dec top cw_done interval<br>ET-A N 5: 1,420<br>limit 5: 1,380<br>[measured]', 'c3'),
        ('dec top ET-A N 1<br>1,152 = input limit<br>(fmt 0)<br>[measured]', 'c3')], 'io', label_col='io')
    y += BH + 20
    p.text(20, y, 1800, 50,
           'Measured = Questa top / core TB with +MEAS (ip3_arch.md 4.3, 4.4; ip1_arch.md 6.8, 8.6), AXI memory model latency 1, no '
           'stall; not board values. [calc] = formula or the ip1calc.py schedule model (ip1_arch.md 6.5). fmt 0 input limit 1,152 vs decoder '
           '276 N + 40: the input is the limit up to N = 4 (1,144) [calc]; fmt 1 lowers it to 576, still above the decoder\'s 316 at N 1 '
           '(ip2_arch.md 4.1) [calc]. Channel model and IP5 are not hardware yet; no ARM time is shown.', fs=10)
    legend(p, 1860, 80, [('c1', 'IP3 encoder'), ('c2', 'IP2 llr_gen'), ('c3', 'IP1 decoder'), ('mem', 'DDR buffer'),
                         ('ext', 'ARM / plan'), ('io', 'label')])
    return p


# ---------------------------------------------------------------------------
# 2 function
# ---------------------------------------------------------------------------
def function():
    p = Page('2 function', 'One call and one codeword, step by step (function level)',
             'Source: rtl/l3/ldpc_dec_top.sv, ldpc_dec_csr.sv, ldpc_enc_top.sv, ldpc_enc_csr.sv, rtl/l2/ldpc_dec_core.sv, '
             'ldpc_enc_core.sv, rtl/l1/dec_ctrl.sv, et_unit.sv, llr_gen.sv, llr_load.sv, out_pack.sv @ %s. Colors = block kind '
             '(hw-arch-drawio). s = CTRL write cycle, v = verdict cycle, e = end.' % COMMIT)
    y = 80
    rows = [
        ('ldpc_dec_top<br>DECODE call', [
            ('CTRL write s<br>latch descriptor<br>check s+1 .. v<br>(C_CHK 2)', 'bus'),
            ('v: start_o<br>out_pack pointers<br>read command<br>(N_B x NCW B)', 'ctrl'),
            ('axi_rd_eng<br>bursts of 16 beats<br>-&gt; llr_gen', 'bus'),
            ('llr_load: sat,<br>column words,<br>rdy (half loaded)', 'dp'),
            ('ldpc_dec_core<br>decode (row 2)<br>cw_done +<br>st_* record', 'dp'),
            ('out_pack: hard cmd<br>+ beats, status<br>cmd + beat', 'dp'),
            ('axi_wr_eng<br>B of the last<br>command: done_o', 'bus'),
            ('end e = NCW-th<br>done; CYCLES<br>= e - s, irq', 'ctrl')]),
        ('ldpc_dec_core<br>one codeword', [
            ('first read t0<br>(LLR half,<br>iteration 1,<br>R_old masked)', 'ctrl'),
            ('layer r: 34 / 35<br>reads, CNU<br>min1 / min2<br>(phase 1)', 'dp'),
            ('F -&gt; P2 (R4)<br>writes of layer r<br>(phase 2, VNU)<br>APP, R, hard', 'dp'),
            ('et_unit: S ^= delta<br>per write<br>(own + 3 other<br>layers), hchg', 'dp'),
            ('iteration end:<br>decision at<br>last write + 3', 'ctrl'),
            ('stop (ET) or limit:<br>next codeword;<br>else next iteration<br>(speculative reads)', 'ctrl'),
            ('cw_done_o =<br>decision + 10<br>(nunsat + 1)', 'ctrl'),
            ('hard half -&gt;<br>out_pack<br>(hd_free returns it)', 'mem')]),
        ('ldpc_enc_top<br>ENCODE call', [
            ('CTRL write s<br>check s+1 .. v<br>(C_CHK 2)', 'bus'),
            ('v: read command<br>(IS x NCW B),<br>write command<br>per codeword', 'ctrl'),
            ('core S_IN:<br>KB = 128 beats<br>(also to FIFO)', 'dp'),
            ('enc_acc: column<br>per 2 beats,<br>group update<br>(RG 2)', 'dp'),
            ('S_WAIT:<br>last group<br>of column 63', 'ctrl'),
            ('S_PAR: NPB = 16<br>parity beats<br>p_o[64 b +: 64]', 'dp'),
            ('axi_wr_eng<br>OB = 1152 B<br>per codeword', 'bus'),
            ('end e = NCW-th<br>write done_o<br>CYCLES = e - s', 'ctrl')]),
        ('llr_gen<br>one input beat', [
            ('in_hs: 64-bit<br>DDR beat', 'bus'),
            ('unpack fmt:<br>8 x int8 /<br>16 x 4 bit /<br>10 x 6 bit', 'dp'),
            ('kv = min(k, rem_q)<br>valid cells', 'ctrl'),
            ('LUT: sext(lut[idx])<br>(fmt 1, 2)', 'dp'),
            ('insert at pair n_a<br>(gearbox buf_q)', 'mem'),
            ('t+1: out beat<br>16 int8 lanes<br>if n_q &gt;= 8 pairs', 'bus')]),
    ]
    for lab, items in rows:
        p.row(20, y, lab, items, 'ctrl', label_col='io')
        y += BH + ROWGAP
    legend(p, 1660, 80, [('bus', 'bus / AXI / CSR'), ('ctrl', 'control / sequencing'), ('dp', 'datapath'), ('mem', 'memory')],
           title='Block kind')
    return p


# ---------------------------------------------------------------------------
# 3 cycle core
# ---------------------------------------------------------------------------
def cycle_core():
    p = Page('3 cycle core', 'ldpc_dec_core: cycle level (one cell = one clock, register at the end of each cell)',
             'Source: rtl/l1/dec_ctrl.sv (pipeline offsets), rtl/l2/ldpc_dec_core.sv, rtl/l0/cyc_shift.sv, cnu_lane.sv, '
             'vnu_lane.sv, ram_sdp.sv, rtl/l1/et_unit.sv @ %s. SH_PIPE 1: A = 3, B = 2, L = 6; ET_LAT 3; m128.' % COMMIT)
    y = 80
    y = p.cycle_section(20, y, 'Read path: one block column per cycle (II 1). c0 = read cycle t',
                        'Reads of a unit follow each other back to back when the scoreboard (R1), Q ring (R3) and F (R4) allow. '
                        'cnu_valid_o at t+A-1, q_we_o at t+A (dec_ctrl).',
                        [('llr_re / app_re +<br>raddr, r_re + raddr<br>(rd_go)', 'io'),
                         ('RAM data; src select<br>+ 7 shifter stages<br>-&gt; u_rsh reg; rold_q', 'calc'),
                         ('cnu_lane: d = a - R_old,<br>|Q|, min1 / min2,<br>sgn, par -&gt; reg; d_o', 'calc'),
                         ('Q ring write<br>{ha, d} (q_we_o)', 'io')],
                        'c3', ii=1, iter_names=['column j', 'column j+1', 'column j+2'])
    y = p.cycle_section(20, y, 'Unit result: last read of a unit at t (c0); F ready for the writes',
                        'cnu_lane LAT_RES 2 after last_i (t+A-1): res_valid_o and the F register at t+A+1; et_unit gets par_any '
                        'there. The first write of the unit loads P2 from F at its w-B (R4: before the next unit\'s F).',
                        [('last read<br>(last_slot)', 'io'), ('shifter', 'calc'), ('CNU last edge<br>(last_i)', 'calc'),
                         ('last_q: F &lt;= f(m1),<br>f(m2), idx, sgn, par;<br>Q write', 'calc'),
                         ('res_valid_o, F valid;<br>et_unit par_valid_i', 'io')],
                        'c3', ii=1, iters=1, iter_names=['unit'])
    y = p.cycle_section(20, y, 'Write path: one block column per cycle (II 1). c0 = w - B (Q ring read)',
                        'A write is planned at w - (L - 1); Q ring read and P2 load at w-B, VNU at w-1, RAM and et_unit write at w.',
                        [('q_re_o + q_raddr_o<br>(rpos slot);<br>vnu_load_o (first)', 'io'),
                         ('q_rdata; vnu_lane:<br>R select, APP sat,<br>h, dlt -&gt; reg', 'calc'),
                         ('APP, R, hard RAM<br>write; et_unit:<br>rotate ds, popcount', 'io'),
                         ('et_unit: s_q ^= s_mask,<br>hchg_acc += -&gt; reg', 'calc')],
                        'c4', ii=1, iter_names=['column k', 'column k+1', 'column k+2'])
    y = p.cycle_section(20, y, 'ET decision: c0 = last write of an iteration (iter_end), ET_LAT 3',
                        'Decision t+3 (dec_valid_o), nunsat_valid_o t + MB + 4 = t+12, core cw_done_o = decision + MB + 5 - ET_LAT '
                        '= t+13 (measured cw_done_o = decision + 10, ip1_arch.md 6.8). The next iteration\'s first write waits '
                        'for the decision (R5): iteration 276 = 273 + 3 [calc].',
                        [('iter_end write;<br>rotate, popcount<br>-&gt; stage A', 'io'), ('S, hchg, chg<br>update', 'calc'),
                         ('S final: row OR,<br>snapshot, banks<br>-&gt; stage B', 'calc'),
                         ('decision:<br>synd_zero, etb_ok,<br>stop (dec_valid_o)', 'io')],
                        'c6', ii=1, iters=1, iter_names=['iteration end'])
    legend(p, 1900, 80, [('c3', 'phase 1 (read, CNU)'), ('c4', 'phase 2 (write, VNU)'), ('c6', 'ET unit'),
                         ('io', 'RAM / handshake step')])
    return p


# ---------------------------------------------------------------------------
# 4 cycle schedule
# ---------------------------------------------------------------------------
def parse_sched():
    """ip1sched.txt rows 'cyc | RD it.layer ... | WR it.layer ...' -> runs [(kind, tag, first, last)]."""
    rows = []
    with open(SCHED) as f:
        for line in f:
            if line.startswith('#') or '|' not in line or line.strip().startswith('cyc'):
                continue
            c, rd, wr = [x.strip() for x in line.split('|')[:3]]
            rows.append((int(c), rd.split()[0] if rd else '', wr.split()[0] if wr else ''))
    runs = []
    for k, kind in ((1, 'RD'), (2, 'WR')):
        cur = None
        for r in rows:
            tag = r[k]
            if cur and tag == cur[1] and r[0] == cur[3] + 1:
                cur[3] = r[0]
            else:
                if cur and cur[1]:
                    runs.append(tuple(cur))
                cur = [kind, tag, r[0], r[0]]
        if cur and cur[1]:
            runs.append(tuple(cur))
    return rows, runs


def cycle_sched():
    p = Page('4 cycle schedule', 'ldpc_dec_core m128: layer and iteration schedule (cycle level)',
             'Source: docs/spec/ip1sched.txt (ip1calc.py model: iteration 10 of a 12-iteration codeword, P = Z, split order, '
             'L 6, ET_LAT 3, Q ring 64) [calc], ip1_arch.md 6.3, 6.5, 6.8 @ %s. RTL dec_ctrl is cycle-identical to the model '
             'without stalls (ip1_arch.md 6.8, Questa).' % COMMIT)
    rows, runs = parse_sched()
    c0, c1 = rows[0][0], rows[-1][0]
    PX = 5
    X0 = 160
    y = 80
    # ruler every 10 cycles
    p.rect(20, y, X0 - 30, 22, 'cycle', 'ext', bold=True, fs=9)
    for c in range((c0 // 10) * 10, c1 + 1, 10):
        if c < c0:
            continue
        p.rect(X0 + (c - c0) * PX, y, 10 * PX, 22, '%d' % c, 'ext', fs=8, align='left')
    y += 30
    col = {'RD': 'c3', 'WR': 'c4'}
    for kind, name in (('RD', 'reads<br>(phase 1)'), ('WR', 'writes<br>(phase 2)')):
        p.rect(20, y, X0 - 30, 50, name, 'io', bold=True, fs=10)
        for k, tag, a, b in runs:
            if k != kind:
                continue
            it, lay = tag.split('.')
            n = b - a + 1
            lab = 'it %s L%s<br>%d' % (it, lay, n) if n >= 8 else ''
            p.rect(X0 + (a - c0) * PX, y, n * PX, 50, lab, col[kind] if it == '10' else 'out', fs=8)
        y += 60
    p.text(X0, y, 1500, 60,
           'One bar = one run of consecutive cycles, 5 px per cycle (label: iteration, layer, number of cycles). Reads of layer r+1 overlap the writes of '
           'layer r; gaps are the model\'s waits: reads of a layer that shares columns with the layer still being written wait for its '
           'writes (scoreboard R1); the writes of iteration 10 start 3 cycles after the last write of iteration 9 (ET decision, R5). '
           'Iteration start to next iteration start: %d cycles [calc].' % (
               next(a for k, t, a, b in runs if k == 'RD' and t == '11.0') - next(a for k, t, a, b in runs if k == 'RD' and t == '10.0')),
           fs=10)
    y += 80
    # codeword period, N = 4 ET stop (closed formula, ip1_arch.md 6.5)
    p.text(20, y, 1800, 22, 'Codeword with an ET stop at N = 4: period = latency = 276 N + 40 = 1,144 cycles [calc, ip1_arch.md 6.5; '
           'measured equal for N 1..4, ip1_arch.md 6.8]. Bars: the decomposition of the formula, 1.25 px per cycle', fs=12,
           bold=True)
    y += 30
    S = 1.25
    x = X0
    p.rect(20, y, X0 - 30, 50, 'codeword<br>(N = 4)', 'io', bold=True, fs=10)
    for i in range(4):
        p.rect(int(x), y, int(276 * S), 50, 'iteration %d<br>276 = 273 + ET_LAT 3' % (i + 1), 'c3', fs=9)
        x += 276 * S
    p.rect(int(x), y, int(40 * S), 50, '+40', 'c6', fs=9)
    x += 40 * S
    p.rect(int(x), y, int(10 * S) + 20, 50, '+10', 'out', fs=8)
    y += 60
    p.text(X0, y, 1500, 60,
           '+40 = L 6 + writes of the last layer 34 + ET_LAT 3 - 3 (no decision wait in the last iteration) [calc]. cw_done_o = final '
           'decision + 10 (MB + 5 - ET_LAT) [measured]. Iteration limit stop: period 276 N (the next codeword\'s reads overlap the last '
           'layer\'s writes), latency 276 N + 40, steady state 276 N + 53 [measured, ip1_arch.md 6.5]. ET off: 273 per iteration.',
           fs=10)
    legend(p, 1760, 80, [('c3', 'reads / iterations'), ('c4', 'writes'), ('out', 'other iteration'), ('c6', 'tail (+40)')])
    return p


# ---------------------------------------------------------------------------
# 5 cycle IO
# ---------------------------------------------------------------------------
def cycle_io():
    p = Page('5 cycle IO', 'llr_load, out_pack and ldpc_enc_core: cycle level (one cell = one clock)',
             'Source: rtl/l1/llr_load.sv, rtl/l1/out_pack.sv, rtl/l2/ldpc_enc_core.sv, rtl/l1/enc_acc.sv @ %s. m128, P = Z = 128, '
             'LPB 16 (BPC 8 beats per column), PKW 128 (2 chunks), encoder BPC 2, RG 2.' % COMMIT)
    y = 80
    y = p.cycle_section(20, y, 'llr_load: one block column at one lane beat per cycle (fmt 1 input rate), II = BPC = 8',
                        'Beat k fills col_q slot k; the column word (D = 1) is written in the cycle after the last beat (llr_we_o), '
                        'with rdy_o on the codeword\'s last column. fmt 0 gives one lane beat every 2 cycles (ip2_arch.md 4.2).',
                        [('beat 0<br>-&gt; col_q', 'calc'), ('beat 1', 'calc'), ('beat 2', 'calc'), ('beat 3', 'calc'),
                         ('beat 4', 'calc'), ('beat 5', 'calc'), ('beat 6', 'calc'), ('beat 7 (col_last)<br>-&gt; wv_q', 'calc'),
                         ('llr_we_o: word c<br>[768]', 'io')],
                        'c2', ii=8, iters=2, iter_names=['column c', 'column c+1'])
    y = p.cycle_section(20, y, 'out_pack: one block column of the hard image (P = Z), 2 beats per 3 cycles',
                        'The next column is read in the cycle its last chunk moves (rd_go needs mv_last) [calc from the RTL '
                        'structure, not measured, hierarchy.md 3.3].',
                        [('rd_go: hd_re_o,<br>hd_raddr_o, un_a_o', 'io'), ('hd_rdata_i, un_sh_i<br>-&gt; u_unrot<br>-&gt; pk_q', 'calc'),
                         ('mv: chunk 0<br>-&gt; ob_q', 'calc'), ('mv_last: chunk 1<br>-&gt; ob_q;<br>wd beat 0', 'calc'),
                         ('wd beat 1<br>(ob_v_q)', 'io')],
                        'c3', ii=3, iter_names=['column c', 'column c+1', 'column c+2'])
    y = p.cycle_section(20, y, 'ldpc_enc_core: one information column (2 beats) and enc_acc row groups (II 2)',
                        'col_go with the 2nd beat; col_v_q the next cycle updates group 0 (rows 0..3), group 1 (rows 4..7) one '
                        'cycle later. Every information beat also enters the output FIFO (out 1 cycle later).',
                        [('beat 0 -&gt; stage_q<br>(+ FIFO)', 'io'), ('beat 1: col_go<br>-&gt; col_q (+ FIFO)', 'io'),
                         ('enc_acc group 0<br>lam_q[0..3] ^= rot', 'calc'), ('enc_acc group 1<br>lam_q[4..7] ^= rot', 'calc')],
                        'c1', ii=2, iter_names=['column c', 'column c+1', 'column c+2'])
    # encoder codeword period (proportional bar)
    p.text(20, y, 1800, 22, 'ldpc_enc_core codeword period = KB G + RG + NPB = 128 + 2 + 16 = 146 cycles [calc = measured, '
           'ip3_arch.md 4.3]', fs=12, bold=True)
    y += 30
    S = 8
    x = 130
    p.rect(20, y, 100, 50, 'codeword', 'io', bold=True, fs=10)
    for w, lab, c in ((128, 'S_IN: 128 information beats (64 columns x 2)', 'c1'), (2, 'RG', 'c6'),
                      (16, 'S_PAR: 16 parity beats', 'c4')):
        p.rect(x, y, w * S, 50, lab, c, fs=9)
        x += w * S
    p.text(130, y + 56, 1500, 40, 'Scale: 8 px per cycle (one codeword). WAIT ends with enc_acc last_o; PAR does not take input; the '
           'next codeword\'s first beat follows the last parity beat [calc, ip3_arch.md 4.3].', fs=10)
    legend(p, 2350, 80, [('c2', 'llr_load'), ('c3', 'out_pack'), ('c1', 'encoder'), ('c4', 'parity beats'),
                         ('c6', 'enc_acc groups'), ('io', 'handshake / memory access')])
    return p


if __name__ == '__main__':
    write(sys.argv[1], [block(), function(), cycle_core(), cycle_sched(), cycle_io()])
