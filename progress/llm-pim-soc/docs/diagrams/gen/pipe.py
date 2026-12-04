#!/usr/bin/env python3
"""llm-pim-soc pipeline diagram spec (hls-pipeline-drawio method, drawio_pipe library).

  python3 pipe.py <out.drawio>        (from docs/diagrams: python3 gen/pipe.py pipeline.drawio)

Pages:
  1 block        one token of the forward pass: kernel order (model/src/fwd_h.c) and which IP runs each kernel
                 in build A and build P, executor batching, measured / calculated PL cycles per token
  2 function     one call of each IP (gemv_acc_top, pim_top LDW / run, attn_top ATTN / KVW, vec_top) and the
                 ARM driver call, step by step
  3 cycle GEMV   gemv_core weight beat and row tail, pim_bank MAC word and the pim_core gather (one cell = one clock)
  4 cycle ATTN   attn_core P1 (attn_score), P2 (exp_unit), P3 (attn_vacc), one position per cycle (hs 8)
  5 cycle VEC    actq_core QUANT, rms_front P4, swi_front A and B

Sources (commit below): RTL files named on each page; the stage of every operation is read from the RTL
(register placement of dotp, mac_row, gemv_scale, rshr_sat, lut_lerp, attn_score, exp_unit, attn_vacc,
actq_core, rms_front, swi_front, pim_bank). Measured cycle counts: docs/spec/gemv_acc.md 5, pim.md 6,
attn.md 6, vec.md 6, system.md 4.4 (Questa, AXI memory model latency 1, no stall; not board values).
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', '..', '..', '..', '..', '.claude', 'skills', 'hw-arch-drawio', 'scripts'))
from drawio_pipe import BH, BW, GX, LW, ROWGAP, Page, write  # noqa: E402

COMMIT = '721e4a9'


def legend(p, x, y, items, title='Colors'):
    p.text(x, y, 200, 18, title, fs=11, bold=True)
    for i, (col, name) in enumerate(items):
        p.rect(x, y + 22 + i * 30, 130, 26, name, col, fs=9)


# ---------------------------------------------------------------------------
# 1 block
# ---------------------------------------------------------------------------
def block():
    p = Page('1 block', 'Forward pass of one token: kernel order and IP per kernel (block level)',
             'Source: model/src/fwd_h.c (lm_h_forward_x), fpga/sys/sw/sx_exec.c, scfg.h, docs/spec/system.md 1.2, 2.2, 4.4 @ %s. '
             'Colors = where the kernel runs when its mask bit is set (G, C, A, R, S, QH, QA, M); bit off = ARM k_exec.' % COMMIT)
    y = 80
    p.row(20, y, 'token<br>(pos, tok)', [
        ('EMBED<br>(ARM)', 'ext'), ('layer l = 0 .. L-1<br>(rows below)', 'io'), ('RMSNORM final<br>vec_top (R)', 'c2'),
        ('GEMV cls (C)<br>A: gemv_acc<br>P: pim', 'c1'), ('ARGMAX (M)<br>vec_top; A with FUSE_AM:<br>argmax_en of the<br>cls call', 'c2'),
        ('next token<br>(argmax)', 'ext')], 'io', label_col='io')
    y += BH + ROWGAP
    p.row(20, y, 'layer l:<br>attention', [
        ('RMSNORM<br>vec_top (R)', 'c2'), (['GEMV q (G)', 'GEMV k (G)', 'GEMV v (G)'], 'c1'), (['ROPE q', 'ROPE k'], 'ext'),
        ('ACTQ K, V<br>per kv head<br>vec_top (QH)<br>-&gt; kc / vc slots', 'c2'),
        ('per head j:<br>ACTQ q (QH, vec)<br>+ ATTN2 (A,<br>attn_top)', 'c6'), ('ACTQ att<br>vec_top (QA)', 'c2'),
        ('GEMV o (G)', 'c1'), ('ADD<br>(ARM)', 'ext')], 'io', label_col='io')
    y += BH + ROWGAP
    p.row(20, y, 'layer l:<br>FFN', [
        ('RMSNORM<br>vec_top (R)', 'c2'), (['GEMV w1 (G)', 'GEMV w3 (G)'], 'c1'), ('SWIGLU<br>vec_top (S)', 'c2'),
        ('GEMV w2 (G)', 'c1'), ('ADD<br>(ARM)', 'ext')], 'io', label_col='io')
    y += BH + ROWGAP
    p.row(20, y, 'build A calls<br>(sys_a_top)', [
        ('gemv_acc_top<br>one call per matrix<br>(row records,<br>P 1, HP0)', 'c1'),
        ('attn_top KV_SRC 1<br>DEFER_AT: one ATTN<br>op per layer,<br>K / V from DDR', 'c6'),
        ('vec_top<br>one call per<br>RMSNORM / SWIGLU /<br>ACTQ / ARGMAX', 'c2'),
        ('cls: y_en +<br>argmax_en<br>(FUSE_AM),<br>no ARGMAX call', 'c1')], 'io', label_col='io')
    y += BH + ROWGAP
    p.row(20, y, 'build P calls<br>(sys_p_top)', [
        ('pim_top init: LDW x 36<br>(bank image, once,<br>36,629 cycles)', 'c1'),
        ('pim_top per token:<br>WRGB (x generation,<br>WRGB_SKIP) + MACAB,<br>RUN per call / batch', 'c1'),
        ('attn_top KV_SRC 0<br>KVW (layer l, pos)<br>then one ATTN op<br>per layer, H_PAR 2', 'c6'),
        ('vec_top<br>one call per<br>RMSNORM / SWIGLU /<br>ACTQ / ARGMAX', 'c2')], 'io', label_col='io')
    y += BH + ROWGAP
    p.row(20, y, 'PL cycles / token<br>260K, build P', [
        ('PIM GEMV<br>one run per token<br>4,499 .. 4,506<br>(measured)', 'c1'),
        ('attention + KVW<br>T 1 / 512: 2,050 / 32,710<br>pos. average 17,380<br>[calc, fit]', 'c6'),
        ('vec, all ops<br>15,680<br>(measured)', 'c2'),
        ('build P total<br>pos. average<br>37,559 .. 38,912<br>[calc]', 'io')], 'io', label_col='io')
    y += BH + ROWGAP
    p.row(20, y, 'PL cycles / token<br>15M, build A', [
        ('GEMV P 1 (43 calls)<br>1,951,992 (measured)<br>of which cls<br>1,184,069 .. 1,184,077', 'c1'),
        ('attention DDR H_PAR 1<br>T 256: 198,403<br>pos. average 102,012<br>[calc, fit]', 'c6'),
        ('vec 85,741<br>(measured);<br>53,726 with ARGMAX<br>fused in cls [calc]', 'c2'),
        ('build A total<br>(FUSE_AM)<br>pos. average 2,107,730<br>[calc]', 'io')], 'io', label_col='io')
    y += BH + 20
    p.text(20, y, 1900, 40,
           'Cycle values: Questa simulation with an AXI memory model of latency 1 and no stall (system.md 4.4, gemv_acc.md 5, pim.md 6.2, attn.md 6.2, '
           'vec.md 6.3), not board measurements; "[calc]" = line fit or sum of the measured parts in system.md 4.4. ARM time, cache maintenance and '
           'AXI-Lite call costs are not included. 260K: L 5, nh 8, nkv 4, hs 8, D 64; 15M: L 6, nh 6, nkv 6, hs 48, D 288 (arch.md 1).', fs=10)
    legend(p, 1980, 80, [('c1', 'GEMV: gemv_acc / pim'), ('c6', 'attention: attn_top'), ('c2', 'vector: vec_top'),
                         ('ext', 'ARM (k_exec)'), ('io', 'structure / sum')])
    return p


# ---------------------------------------------------------------------------
# 2 function
# ---------------------------------------------------------------------------
def function():
    p = Page('2 function', 'One call of each IP and of the driver (function level)',
             'Source: rtl/l3/*_top.sv, rtl/l3/*_csr.sv, rtl/l2/*_core.sv, rtl/l1/pim_ctrl.sv, fpga/sys/sw/drv_com.c, sx_exec.c @ %s. '
             'Colors = block kind (hw-arch-drawio): bus / AXI, control, datapath, memory, external. s = CTRL write cycle, v = verdict cycle.' % COMMIT)
    y = 80
    rows = [
        ('gemv_acc_top<br>GEMV call', [
            ('CTRL write s<br>u_csr latch,<br>umul_seq check<br>s+1 .. v (9)', 'bus'), ('v + 1: core start,<br>sequencer load', 'ctrl'),
            ('x cmd (X_ADDR,<br>N B) -&gt; axi_rd_eng<br>-&gt; x buffer (LOADX)', 'bus'),
            ('row record cmd<br>(ROWS x RB B)<br>header + ceil(N/8)<br>beats per row', 'bus'),
            ('mac_row: 8 MAC<br>per beat, row sum<br>gemv_scale -&gt; y', 'dp'), ('y merge<br>(row order)<br>argmax_red', 'ctrl'),
            ('packer: 2 y / beat<br>axi_wr_eng (Y_ADDR,<br>4 ROWS B)', 'bus'), ('end e: cores done,<br>last B, argmax done<br>CYCLES = e - s', 'ctrl')]),
        ('pim_top<br>run (per token)', [
            ('CMD0..3 + CMD_PUSH<br>check 9 cycles<br>-&gt; command FIFO<br>(32 x 128)', 'bus'), ('CTRL RUN (s)<br>commands -&gt; pim_ctrl<br>from s + 1', 'ctrl'),
            ('WRGB: read x<br>(n B) -&gt; pim_gb<br>(2 beats per word)', 'mem'),
            ('MACAB: wr cmd,<br>rounds of 4 rows,<br>nw lock-step words<br>(4 banks + gb)', 'ctrl'),
            ('pim_bank: 16 MAC<br>per word, MAC_REG<br>(L_BANK 5)', 'dp'), ('gather: bank 0..3,<br>1 / cycle -&gt;<br>gemv_scale', 'dp'),
            ('y FIFO (32) -&gt;<br>packer -&gt; axi_wr_eng', 'bus'), ('end: FIFO empty,<br>core idle, last B<br>CYCLES = e - s', 'ctrl')]),
        ('pim_top<br>LDW (init)', [
            ('LDW cmd<br>(rows, n, base,<br>addr)', 'ctrl'), ('u_lmul: rows x<br>(1 + ceil(n/8))<br>(LDW_CYC 9)', 'dp'),
            ('read row records<br>8 x product B', 'bus'), ('header beat -&gt; wm<br>(tag of word 0)', 'ctrl'),
            ('2 beats -&gt; one<br>144-bit word<br>(lanes &gt;= n = 0)', 'dp'), ('bank write: row<br>mod 4, base +<br>(row div 4) nw + w', 'mem'),
            ('LFILL: zero words<br>for the empty slots<br>of the last round', 'mem')]),
        ('attn_top<br>ATTN op (layer)', [
            ('CTRL write s<br>check s+1 .. v<br>(10 BRAM / 18 DDR)', 'bus'), ('engine e: SCAN<br>heads with (h / KVMUL)<br>mod H_PAR = e', 'ctrl'),
            ('QCMD / QHDR:<br>q record read,<br>{qm, qe} header', 'bus'), ('attn_core Q, P1:<br>K pass -&gt; scores<br>s, mx (attn_score)', 'dp'),
            ('P2: exp_unit<br>e = 2^-(s - mx)<br>sum of e', 'dp'), ('DIV: R = 2^48 / sum<br>(udiv_seq, 34 cycles)', 'dp'),
            ('P3: V pass<br>p, w, acc += w V<br>(attn_vacc)', 'dp'), ('O: o[i] out,<br>write arbiter -&gt;<br>packer -&gt; axi_wr_eng', 'bus'),
            ('next head of the<br>engine, or ES_DONE;<br>end: last B', 'ctrl')]),
        ('attn_top<br>KVW op (build P)', [
            ('CTRL write s<br>(op 2), check', 'bus'), ('per kv head: 4 read<br>commands (K row,<br>V row, ks, vs)', 'ctrl'),
            ('beats on read<br>port 0 -&gt; kwd_*<br>assembly', 'dp'), ('kv_store write<br>word [210] at<br>LAYER x TMAX + POS', 'mem'),
            ('last kv head<br>written: end<br>(48 CYCLES)', 'ctrl')]),
        ('vec_top<br>RMSNORM call', [
            ('CTRL write s<br>1-cycle check<br>(v = s + 1)', 'bus'), ('read cmds IN0 (x,<br>4N B), IN1 (g, 2N B)', 'bus'),
            ('unpacker -&gt; rms_front<br>P1: x -&gt; buffer,<br>amax; K', 'ctrl'), ('P2: ss = sum xs^2<br>u = ss + rshr(epsc, 2k)<br>rsqrt_nr (15)', 'dp'),
            ('P4: y = sat32(rshr<br>(xs g rm, sh))', 'dp'), ('actq_core LOAD,<br>SET0 / SET1,<br>2 divisions (26 each)', 'dp'),
            ('QUANT: q = clamp<br>(rshr(v R, 40 - e))', 'dp'), ('packer: q beats,<br>scale beat {e, m}<br>-&gt; OUT, SCL', 'bus')]),
        ('ARM driver<br>call (one IP call)', [
            ('sx_exec: category,<br>barrier, guard', 'ext'), ('dw(): shadowed<br>register writes<br>(changed only)', 'ext'),
            ('hal_dsb, CTRL =<br>op &lt;&lt; 4 | 1<br>(drv_go)', 'ext'), ('poll STATUS<br>until busy = 0<br>(timeout: IPERR)', 'ext'),
            ('ERR W1C;<br>CYCLES, RD_STALL,<br>WR_STALL (run P / K)', 'ext'), ('consumer invalidate<br>of outputs the ARM<br>reads later', 'ext')]),
    ]
    for lab, items in rows:
        p.row(20, y, lab, items, 'ctrl', label_col='io')
        y += BH + ROWGAP
    legend(p, 1840, 80, [('bus', 'bus / AXI / CSR'), ('ctrl', 'control / sequencing'), ('dp', 'datapath'), ('mem', 'memory'),
                         ('ext', 'ARM software')], title='Block kind')
    return p


# ---------------------------------------------------------------------------
# 3 cycle GEMV
# ---------------------------------------------------------------------------
def cycle_gemv():
    p = Page('3 cycle GEMV', 'gemv_core and pim_core: cycle level (one cell = one clock, register at the end of each cell)',
             'Source: rtl/l2/gemv_core.sv, rtl/l1/mac_row.sv, rtl/l0/dotp.sv, rtl/l1/gemv_scale.sv, rtl/l1/pim_bank.sv, rtl/l1/pim_ctrl.sv, '
             'rtl/l2/pim_core.sv @ %s. DOT_PIPE 2, SCALE_PIPE 3. Three consecutive iterations offset by II.' % COMMIT)
    y = 80
    y = p.cycle_section(20, y, 'gemv_core: weight beats of a row (II 1, one 64-bit beat = 8 int8 lanes per cycle)',
                        'Stages from the RTL: ws_* registers and x buffer read (RD_LAT 1) in c0, dotp PIPE 2 (products, adder tree), '
                        'mac_row accumulator. The header beat of each row only loads wm_q.',
                        [('w beat hs:<br>ws_data_q, x buffer<br>read (bidx_q - 1)', 'io'), ('8 x int8 x int8<br>products -&gt; reg', 'calc'),
                         ('adder tree<br>(3 levels) -&gt; reg', 'calc'), ('acc_q += sum<br>(first: = sum)', 'calc')],
                        'c1', ii=1, iter_names=['beat j', 'beat j+1', 'beat j+2'])
    y = p.cycle_section(20, y, 'gemv_core: row tail after the last beat of row r (II = 1 + ceil(n/8); drawn for ceil(n/8) = 1, II 2)',
                        'c0 .. c3 as above for the last beat; L_PIPE 9 = x buffer 1 + mac_row 3 + gemv_scale 3 + FIFO 1 + done 1. '
                        '260K n 64: II 9; 15M n 288: II 37. Measured: C = ceil(n/8) + rows (1 + ceil(n/8)) + 9 (hierarchy.md 3.5).',
                        [('last beat hs,<br>x buffer read', 'io'), ('products<br>-&gt; reg', 'calc'), ('adder tree<br>-&gt; reg', 'calc'),
                         ('acc_q += sum,<br>av_q', 'calc'), ('acc_valid:<br>S = acc x wm<br>[41] -&gt; reg', 'calc'),
                         ('P = S x xm<br>[58] -&gt; reg', 'calc'), ('rshr_sat(P, sh)<br>sat32 -&gt; reg', 'calc'),
                         ('y FIFO write', 'io'), ('y_valid_o<br>(FIFO out)', 'io')],
                        'c1', ii=2, iter_names=['row r', 'row r+1', 'row r+2'])
    y = p.cycle_section(20, y, 'pim_bank (all 4 banks in lock step): words of a round (II 1, one 144-bit word = 16 int8 lanes per bank per cycle)',
                        'pim_ctrl issues mr_en / mr_addr and gb_rd_en in c0; bank RAM and pim_gb have read latency 1. LATENCY = 3 + DOT_PIPE = 5: '
                        'MAC_REG valid in c5 of the round\'s last word.',
                        [('m_issue: 4 bank<br>RAMs + gb read<br>word w', 'io'), ('rdata, x_i:<br>16 products<br>-&gt; reg', 'calc'),
                         ('adder tree<br>(4 levels) -&gt; reg', 'calc'), ('acc += sum<br>(mac_row)', 'calc'),
                         ('row end only:<br>acc_valid -&gt; MAC_REG<br>&lt;= acc, wm', 'calc'), ('row end only:<br>res_valid_o (MAC_REG<br>holds the row)', 'io')],
                        'c4', ii=1, iter_names=['word w', 'word w+1', 'word w+2'])
    y = p.cycle_section(20, y, 'pim_core gather and scale: the 4 results of a round, one bank per cycle (II 1), starting c5 of the last word',
                        'Gather delay line LD = L_BANK - 1 = 4 in pim_ctrl; gemv_scale PIPE 3 is shared by the banks. A round may end at least NB = 4 '
                        'cycles after the previous one. Measured: C_mac = ceil(rows/4) ceil(n/16) + 12 (pim.md 6.1).',
                        [('g_valid, g_sel = b<br>mux MAC_REG[b]:<br>S = acc x wm -&gt; reg', 'calc'), ('P = S x xm<br>-&gt; reg', 'calc'),
                         ('rshr_sat(P, sh)<br>-&gt; reg', 'calc'), ('y FIFO write<br>{s_last, y}', 'io')],
                        'c4', ii=1, iter_names=['bank 0', 'bank 1', 'bank 2'], c0=5)
    legend(p, 1900, 80, [('c1', 'gemv_core compute'), ('c4', 'pim compute'), ('io', 'handshake / memory access')])
    return p


# ---------------------------------------------------------------------------
# 4 cycle ATTN
# ---------------------------------------------------------------------------
def cycle_attn():
    p = Page('4 cycle ATTN', 'attn_core passes P1, P2, P3: cycle level (one cell = one clock)',
             'Source: rtl/l2/attn_core.sv, rtl/l1/attn_score.sv, rtl/l1/exp_unit.sv, rtl/l0/lut_lerp.sv, rtl/l1/attn_vacc.sv @ %s. '
             'DOT_PIPE 2, SH_PIPE 1, RS_PIPE 1, LUT_PIPE 2. hs 8 (260K): one KV beat per position, so one position per cycle (II 1).' % COMMIT)
    y = 80
    y = p.cycle_section(20, y, 'P1: attn_score, K beat of position t (II 1 for hs 8; hs 48 = 6 beats per position, the score stages run once '
                        'per position)', 'LATENCY = DOT_PIPE + 3 + SH_PIPE = 6 from the last beat to s_valid.',
                        [('kv_hs: kmask,<br>8 x (16 x 16)<br>products -&gt; reg', 'calc'), ('adder tree<br>-&gt; dsum reg', 'calc'),
                         ('stage A: acc_q,<br>emin, mmax, have', 'calc'), ('stage B: rshr(acc, d0)<br>cB = qm x km<br>-&gt; reg', 'calc'),
                         ('stage C: x = r x cB<br>[58] -&gt; reg', 'calc'), ('stage D: rshr_sat<br>sat32 -&gt; s reg', 'calc'),
                         ('s_valid: p buffer,<br>vs buffer write,<br>mx_q update', 'io')],
                        'c6', ii=1, iter_names=['position t', 'position t+1', 'position t+2'])
    y = p.cycle_section(20, y, 'P2: exp_unit, score s[t] (II 1)',
                        'exp_unit LATENCY = 1 + RS_PIPE + LUT_PIPE = 4 (e_in_q to e_valid).',
                        [('p buffer read s[t]', 'io'), ('d = s - mx (clamp)<br>d x 47274 -&gt; reg', 'calc'),
                         ('w = rshr(prod, 15)<br>-&gt; reg', 'calc'), ('LUT read<br>T[idx], T[idx+1]<br>-&gt; reg', 'calc'),
                         ('lerp e -&gt; reg', 'calc'), ('rshr(e, I) (comb);<br>p buffer write e,<br>sum_q += e', 'io')],
                        'c6', ii=1, iter_names=['score t', 'score t+1', 'score t+2'])
    y = p.cycle_section(20, y, 'P3: attn_vacc, V beat of position t (II 1 for hs 8)',
                        'p_valid_o LAT_P 2 after b_valid_i (c1), accumulator LAT_MAC 6. Then DIV (34 cycles, before P3) and O (hs outputs). '
                        'Measured: attn_core C = 3T + 69 for hs 8 (attn.md 6.1).',
                        [('V beat hs; p buffer<br>(e[t]) and vs buffer<br>read', 'io'), ('stage 1: e x R<br>-&gt; reg', 'calc'),
                         ('stage 2: p = (eR +<br>2^31) &gt;&gt; 32 -&gt; reg', 'calc'), ('stage 3: p x vm<br>-&gt; reg; p to out FIFO', 'calc'),
                         ('stage 4: w = rshr_sat<br>-&gt; reg', 'calc'), ('stage 5: w x V<br>8 lanes -&gt; reg', 'calc'),
                         ('stage 6: acc[i]<br>+= m5', 'calc')],
                        'c6', ii=1, iter_names=['position t', 'position t+1', 'position t+2'])
    legend(p, 1900, 80, [('c6', 'attention compute'), ('io', 'handshake / memory access')])
    return p


# ---------------------------------------------------------------------------
# 5 cycle VEC
# ---------------------------------------------------------------------------
def cycle_vec():
    p = Page('5 cycle VEC', 'vec_core units: cycle level (one cell = one clock)',
             'Source: rtl/l1/actq_core.sv, rtl/l1/rms_front.sv, rtl/l1/swi_front.sv, rtl/l0/lut_lerp.sv @ %s. LUT_PIPE 2. One element per cycle.'
             % COMMIT)
    y = 80
    y = p.cycle_section(20, y, 'actq_core QUANT: element i (II 1 while the q FIFO credit allows)',
                        'Credit: f_level + in flight &lt; Q_DEPTH 8. Measured ACTQ 2n + 59 (vec.md 6.1).',
                        [('b_re: buffer<br>read v[i]', 'io'), ('prod_q = v x R<br>(32 x 25) -&gt; reg', 'calc'),
                         ('u_q rshr_sat<br>(40 - e) 57 -&gt; 17<br>-&gt; reg', 'calc'), ('clamp +-qmax;<br>u_qf write', 'io'),
                         ('q_valid_o<br>(FIFO out)', 'io')],
                        'c2', ii=1, iter_names=['element i', 'element i+1', 'element i+2'])
    y = p.cycle_section(20, y, 'rms_front P4: element i (II 1)',
                        'RTL comment c0 .. c4 (rms_front.sv): the same pipeline serves P2 (ss += xs^2). Measured RMSNORM 4n + 87.',
                        [('take g[i],<br>buffer read x[i]', 'io'), ('xs = clamp(rshr(x, k))<br>-&gt; reg', 'calc'),
                         ('m3 = xs x g<br>-&gt; reg', 'calc'), ('pr4 = m3 x rm<br>[48] -&gt; reg', 'calc'),
                         ('u_y rshr_sat(sh)<br>-&gt; reg', 'calc'), ('y_valid -&gt;<br>actq_core LOAD', 'io')],
                        'c2', ii=1, iter_names=['element i', 'element i+1', 'element i+2'])
    y = p.cycle_section(20, y, 'swi_front phase A: h1[i] (II 1)',
                        'lut_lerp SIGM PIPE 2: registered table read, register after the interpolation, sign correction at the output.',
                        [('take h1: SIGM table<br>read -&gt; reg', 'calc'), ('lerp -&gt; reg', 'calc'),
                         ('s (sign fix);<br>pa = h1 x s [50]<br>-&gt; reg', 'calc'), ('u_silu rshr(16)<br>-&gt; reg', 'calc'),
                         ('buffer write<br>silu[i]', 'io')],
                        'c2', ii=1, iter_names=['element i', 'element i+1', 'element i+2'])
    y = p.cycle_section(20, y, 'swi_front phase B: h3[i] (II 1)',
                        'g stream LATENCY 3 (no backpressure; actq_core takes every g). Measured SWIGLU 3n + 67.',
                        [('take h3, buffer<br>read silu[i]', 'io'), ('pb = silu x h3<br>[64] -&gt; reg', 'calc'),
                         ('clamp 62 b,<br>u_g rshr_sat(16)<br>-&gt; reg', 'calc'), ('g_valid -&gt;<br>actq_core LOAD', 'io')],
                        'c2', ii=1, iter_names=['element i', 'element i+1', 'element i+2'])
    legend(p, 1900, 80, [('c2', 'vector compute'), ('io', 'handshake / memory access')])
    return p


if __name__ == '__main__':
    write(sys.argv[1], [block(), function(), cycle_gemv(), cycle_attn(), cycle_vec()])
