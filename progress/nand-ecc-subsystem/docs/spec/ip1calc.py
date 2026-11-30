# IP1 (LDPC layered min-sum decoder) [계산] values for docs/spec/ip1_arch.md and hierarchy.md:
#   [1] schedule: block-column read/write order per layer (scope.md D3 'split'), a cycle-level model of
#       the decoder control (dynamic RAW scoreboard, one APP read + one APP write per cycle, Q ring,
#       CNU result registers, ET decision gating, speculative next iteration with abort), and an
#       INDEPENDENT checker that replays every memory access in cycle order and compares the version
#       each read sees with the version program order (golden layered order) requires.
#   [2] cycles per iteration / codeword, throughput at 100 MHz, lane count P = Z / D.
#   [3] ROM contents (read/write order, shifts, syndrome relative shifts, unload shifts).
#   [4] memories and BRAM36 mapping (with and without the parity bits), Q ring depth.
#   [5] shifter mux counts, LUT/FF estimates (assumptions printed), DSP count.
# Standard library only, no arguments. Run from the project root:
#   python3 -I -B docs/spec/ip1calc.py > docs/spec/ip1calc.txt     (also writes docs/spec/ip1sched.txt)
# Nothing here is measured. Values from the code table and the model are [계산]; every per-LUT figure
# is an assumption and is labelled [추정].
import math
import os

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))
TAB = os.path.join(ROOT, 'model', 'code', 'qc_m128.txt')
SCHED_OUT = os.path.join(ROOT, 'docs', 'spec', 'ip1sched.txt')
F_CLK = 100e6
W_CH, W_M, W_A = 6, 7, 8          # IP1 default format (scope.md decision 2)
NMS_NUM = 12
IN_BEATS = 9216 // 8              # LLR int8, 64-bit HP beats per codeword
OUT_BEATS = 9216 // 64            # hard decisions, 1152 B


def read_table(path):
    rows = [l.split() for l in open(path) if l.strip() and not l.startswith('#')]
    mb_, nb_, z_ = map(int, rows[0])
    return mb_, nb_, z_, [list(map(int, r)) for r in rows[1:]]


mb, nb, Z, S = read_table(TAB)
n, k = nb * Z, (nb - mb) * Z
cols = [[c for c in range(nb) if S[r][c] >= 0] for r in range(mb)]
dc = [len(x) for x in cols]
E = sum(dc)
lay_of = {c: [r for r in range(mb) if S[r][c] >= 0] for c in range(nb)}
FIRST = {c: lay_of[c][0] for c in range(nb)}
LAST = {c: lay_of[c][-1] for c in range(nb)}
DV = max(len(v) for v in lay_of.values())


def prev_layer(r, c):
    ls = lay_of[c]
    return ls[ls.index(r) - 1]           # index -1 wraps to the last layer (previous iteration)


def orders(mode):
    """(read order, write order) of block columns per layer. 'nat': ascending. 'split' (scope.md D3,
    s1calc.py): read the columns not shared with the previous layer first, write first the columns
    the next layer reads, in the next layer's read order. Phase 2 may emit edges in any order."""
    rd = []
    for r in range(mb):
        prv = set(cols[(r - 1) % mb])
        if mode == 'nat':
            rd.append(list(cols[r]))
        else:
            rd.append([c for c in cols[r] if c not in prv] + [c for c in cols[r] if c in prv])
    wr = []
    for r in range(mb):
        if mode == 'nat':
            wr.append(list(cols[r]))
            continue
        pos = {c: i for i, c in enumerate(rd[(r + 1) % mb])}
        wr.append(sorted(cols[r], key=lambda c: (pos.get(c, 10 ** 6), c)))
    return rd, wr


# ------------------------------------------------------------------------------------------------
class Sim:
    """Cycle model of the decoder core control.
    Pipeline (one block word per cycle):  read address cycle t (APP or LLR buffer, and R)
      -> Q buffer write at t + A (A = RAM 1 + shifter registers + lane register)
      -> last read of a unit at r_end: CNU result into register F at r_end + A + 1
      -> phase 2: Q buffer read at w - B, APP/R/hard write address cycle w (B = Q RAM 1 + VNU register)
      L = A + 1 + B = cycles from the last read to the first write when nothing waits.
    Unit = (layer r, check set g), g < D = Z / P. P = Z: one unit per layer.
    Storage 'rel' (P = Z only): APP word kept in the lane order of the layer that wrote it last, the read
      shifter applies the relative shift, no write shifter. 'abs': natural order (strided words when
      D > 1: word b holds variables t = b (mod D)), read rotate + inverse rotate on write.
    Control rules (what the RTL does, not a precomputed table):
      R1 read of APP word (c, b) waits while an earlier unit that read (c, b) has not written it
         (scoreboard). In iteration 1 the first layer of a column reads the LLR buffer instead.
      R2 one read per cycle (APP or LLR), one write per cycle; writes of a unit are consecutive and in
         unit order.
      R3 Q ring of QD entries: a read waits if its Q slot is still live.
      R4 one CNU accumulator set, one result register F, one phase-2 register P2: the last read of a
         unit waits until the previous unit has moved F to P2.
      R5 ET on: the first write of iteration i + 1 waits for the ET decision of iteration i
         (ET_LAT cycles after its last write). Reads of iteration i + 1 start speculatively; if the
         decision is 'stop' they are dropped and the next codeword starts reading. The first write of
         a new codeword also waits ET_LAT after the previous codeword's last write (its ok flag comes
         from the same syndrome register).
      R6 at the iteration limit there is no speculation: the next codeword starts right away."""

    def __init__(self, D=1, L=6, B=2, et_lat=3, qd=64, et=True, store='rel', order='split',
                 enforce=True):
        assert Z % D == 0 and (store == 'abs' or D == 1)
        self.D, self.L, self.B, self.A = D, L, B, L - 1 - B
        assert self.A >= 1
        self.et_lat, self.qd, self.et, self.store, self.enforce = et_lat, qd, et, store, enforce
        self.rd, self.wr = orders(order)
        self.units = []   # per layer, per g: (reads [(c, word, src_first)], writes [(c, word, rpos)])
        for r in range(mb):
            per_g = []
            for g in range(D):
                def word(c):
                    return 0 if store == 'rel' else (g + S[r][c]) % D
                reads = [(c, word(c), FIRST[c] == r) for c in self.rd[r]]
                rpos = {c: i for i, c in enumerate(self.rd[r])}
                writes = [(c, word(c), rpos[c]) for c in self.wr[r]]
                per_g.append((reads, writes))
            self.units.append(per_g)

    def run(self, cws):
        """cws: list of (iterations N, stop 'et' or 'max'). Returns event log and timing marks."""
        ev = []           # (t, prio, mem, addr, kind, tag)  prio 0 read, 1 write (read-first RAMs)
        sb = {}           # scoreboard: APP word -> scheduled write cycle of its pending/latest writer
        qrd = {}          # Q slot -> cycle of the phase-2 read of its occupant
        qptr = 0
        t = 0
        we_prev = -10 ** 9      # last write cycle (any unit)
        ws_prev = -10 ** 9      # first write cycle of the previous unit
        marks = []              # per codeword dict
        A, B, L, D = self.A, self.B, self.L, self.D
        it_start = {}
        sched = []              # (t, 'R'/'W', cw, it, r, g, c, word, slot/rpos, src) for the table

        def do_reads(cw, it, r, g, reads, limit=None):
            nonlocal t, qptr
            rend = None
            for j, (c, b, fst) in enumerate(reads):
                need = t
                src = 'LLR' if (it == 1 and fst) else 'APP'
                if limit is not None and src == 'APP' and r != FIRST[c] and self.enforce:
                    return None     # speculative read whose producer is a speculative (unwritten) unit:
                                    # the scoreboard holds it until the abort

                if src == 'APP' and self.enforce:
                    need = max(need, sb.get((c, b), -10 ** 9) + 1)              # R1
                slot = qptr % self.qd
                need = max(need, qrd.get(slot, -10 ** 9) - A)                   # R3
                if j == len(reads) - 1:
                    need = max(need, ws_prev - B - A - 1)                       # R4
                if limit is not None and need > limit:
                    return None
                t = need
                if src == 'APP':
                    exp = (cw, it, prev_layer(r, c)) if r != FIRST[c] else (cw, it - 1, LAST[c])
                    ev.append((t, 0, 'APP', (c, b), 'R', exp))
                else:
                    ev.append((t, 0, 'LLR', (c, b), 'R', None))
                ev.append((t, 0, 'R', (r, c, g), 'R', (cw, it - 1, r) if it > 1 else None))
                ev.append((t + A, 1, 'Q', slot, 'W', (cw, it, r, g, j)))
                sched.append((t, 'R', cw, it, r, g, c, b, slot, src))
                qptr += 1
                rend = t
                t += 1
            return rend

        last_w_iter = None
        for cw, (N, stop) in enumerate(cws):
            m = {'start': t}
            for it in range(1, N + 1):
                it_start[(cw, it)] = t
                for r in range(mb):
                    for g in range(D):
                        reads, writes = self.units[r][g]
                        qbase = qptr
                        rend = do_reads(cw, it, r, g, reads)
                        ws = max(rend + L, we_prev + 1)
                        if r == 0 and g == 0 and last_w_iter is not None and (
                                (self.et and it > 1) or (it == 1 and self.et_lat > 0)):
                            # R5: next iteration waits for the ET decision; a new codeword waits for
                            # the previous codeword's final syndrome (ok flag, S register reuse)
                            ws = max(ws, last_w_iter + 1 + self.et_lat)
                        rpos_slot = {j: (qbase + j) % self.qd for j in range(len(reads))}
                        for i, (c, b, rp) in enumerate(writes):
                            tw = ws + i
                            ev.append((tw, 1, 'APP', (c, b), 'W', (cw, it, r)))
                            ev.append((tw, 1, 'R', (r, c, g), 'W', (cw, it, r)))
                            ev.append((tw - B, 0, 'Q', rpos_slot[rp], 'R', (cw, it, r, g, rp)))
                            qrd[rpos_slot[rp]] = tw - B
                            sb[(c, b)] = tw
                            sched.append((tw, 'W', cw, it, r, g, c, b, rp, ''))
                        ws_prev = ws
                        we_prev = ws + len(writes) - 1
                last_w_iter = we_prev
            m['last_read'] = t - 1
            m['last_write'] = we_prev
            m['decision'] = we_prev + self.et_lat if self.et else we_prev
            if stop == 'et' and self.et:
                # speculative reads of iteration N + 1 until the decision, then abort
                for r in range(mb):
                    done = False
                    for g in range(D):
                        rs = do_reads(cw, N + 1, r, g, self.units[r][g][0], limit=m['decision'])
                        if rs is None or t > m['decision']:
                            done = True
                            break
                    if done:
                        break
                t = max(t, m['decision'] + 1)
            marks.append(m)
        return ev, marks, it_start, sched


def check(ev):
    """Independent replay: apply events in cycle order (reads before writes in the same cycle,
    read-first RAMs) and compare the version each checked read sees with its program-order
    expectation. Also counts port conflicts (more than one read or write of a memory per cycle)."""
    state = {}
    bad = 0
    ports = {}
    first_bad = None
    for t, prio, mem, addr, kind, tag in sorted(ev, key=lambda e: (e[0], e[1])):
        key = (t, 'LLR/APP' if mem in ('APP', 'LLR') and kind == 'R' else mem, kind)
        ports[key] = ports.get(key, 0) + 1
        if kind == 'W':
            state[(mem, addr)] = tag
        elif tag is not None and mem != 'LLR':
            if state.get((mem, addr)) != tag:
                bad += 1
                if first_bad is None:
                    first_bad = (t, mem, addr, tag, state.get((mem, addr)))
    pc = sum(1 for v in ports.values() if v > 1)
    return bad, pc, first_bad


def steady(sim, iters=12):
    ev, marks, its, _ = sim.run([(iters, 'max')])
    return its[(0, iters - 1)] - its[(0, iters - 2)], ev, marks, its


def q_live_max(ev):
    """maximum number of Q entries written and not yet read (needed ring depth)"""
    w = sorted(e[0] for e in ev if e[2] == 'Q' and e[4] == 'W' and e[5] is not None)
    r = sorted(e[0] for e in ev if e[2] == 'Q' and e[4] == 'R')
    live = best = 0
    i = j = 0
    while i < len(w):
        if j < len(r) and r[j] < w[i]:
            live -= 1
            j += 1
        else:
            live += 1
            best = max(best, live)
            i += 1
    return best


def cw_period(sim, N, stop, ncw=8):
    ev, marks, _, _ = sim.run([(N, stop)] * ncw)
    bad, pc, _ = check(ev)
    per = marks[ncw - 1]['start'] - marks[ncw - 2]['start']
    lat = marks[0]['decision'] - marks[0]['start'] + 1
    return per, lat, bad, pc


# ================================================================================================
print('code: %s  mb %d nb %d Z %d  n %d k %d  block edges %d  dc per layer %s  dv_max %d' %
      (os.path.relpath(TAB, ROOT), mb, nb, Z, n, k, E, dc, DV))
print('format (w_ch, w_m, w_a) = (%d, %d, %d), NMS %d/16, EXACT APP update; clock %.0f MHz assumed'
      % (W_CH, W_M, W_A, NMS_NUM, F_CLK / 1e6))
print('first layer of each column: %s' % ''.join(str(FIRST[c]) for c in range(nb)))
print('last  layer of each column: %s' % ''.join(str(LAST[c]) for c in range(nb)))

print('\n[1] schedule (P = Z = %d, storage rel, B = 2, Q ring 64, model rules R1..R6 in the class doc)' % Z)
print('    hazard = reads that see a different version than the golden layered order; port = cycles with'
      ' two reads or two writes on one memory')
print('    %-6s %-3s %-4s %-7s | %-9s %-7s %-6s %-5s | %s' %
      ('order', 'L', 'ET', 'ET_LAT', 'cyc/iter', 'stall', 'hazard', 'port', 'note'))
base_rows = []
for order in ('split', 'nat'):
    for L in (4, 5, 6, 7, 8, 9, 10):
        for et, lat in ((False, 0), (True, 3)):
            sim = Sim(L=L, et=et, et_lat=lat, order=order)
            cyc, ev, marks, its = steady(sim)
            bad, pc, _ = check(ev)
            base_rows.append((order, L, et, cyc, bad, pc))
            print('    %-6s %-3d %-4s %-7s | %-9d %-7d %-6d %-5d |' %
                  (order, L, 'on' if et else 'off', lat if et else '-', cyc, cyc - E, bad, pc))
print('    lower bound (one block word per cycle): %d cycles/iteration' % E)

print('\n    ET decision latency sweep (split, L 6): ET_LAT -> cycles/iteration')
print('    ' + ', '.join('%d -> %d' % (lat, steady(Sim(L=6, et=True, et_lat=lat))[0]) for lat in range(0, 7)))

print('\n    negative control (checker sensitivity): scoreboard R1 disabled, schedule otherwise the same')
for order, L, et in (('nat', 6, False), ('split', 6, False), ('split', 8, False), ('split', 6, True),
                     ('split', 12, False), ('split', 16, False)):
    sim = Sim(L=L, et=et, order=order, enforce=False)
    ev, marks, its, _ = sim.run([(6, 'max')])
    bad, pc, fb = check(ev)
    sim2 = Sim(L=L, et=et, order=order, enforce=True)
    cyc2 = steady(sim2)[0]
    print('    %-5s L %-2d ET %-3s: hazards seen by the checker without R1 = %d (with R1: %d cycles/iteration)%s'
          % (order, L, 'on' if et else 'off', bad, cyc2,
             ('  first: t %d %s %s want %s got %s' % fb) if fb else ''))

print('\n    multi-codeword runs (split, L 6, ET_LAT 3): per-codeword period (start to next start), '
      'latency (start to ET decision)')
print('    %-3s | %-22s | %-22s | %s' % ('N', 'stop by ET at N', 'stop at limit N', 'hazard/port all runs'))
tot_bad = tot_pc = 0
per_tab = {}
for N in (1, 2, 3, 4, 5, 6, 8, 10, 15, 20):
    pe, le, b1, p1 = cw_period(Sim(L=6, et=True), N, 'et')
    pm, lm, b2, p2 = cw_period(Sim(L=6, et=True), N, 'max')
    per_tab[N] = (pe, pm, le, lm)
    tot_bad += b1 + b2
    tot_pc += p1 + p2
    print('    %-3d | period %5d lat %5d | period %5d lat %5d | %d/%d' % (N, pe, le, pm, lm, b1 + b2, p1 + p2))
mix = [(3, 'et'), (1, 'et'), (20, 'max'), (2, 'et'), (5, 'et'), (4, 'max'), (1, 'max'), (7, 'et')]
ev, marks, _, _ = Sim(L=6, et=True).run(mix)
bm, pm_, _ = check(ev)
print('    mixed sequence %s: hazard %d, port %d' % (mix, bm, pm_))
tot_bad += bm
tot_pc += pm_
sim = Sim(L=6, et=True)
cyc6, ev6, _, _ = steady(sim)
print('    Q ring: max live entries %d (ring 64)' % q_live_max(ev6))
for qd in (40, 48, 64):
    print('      ring %d -> %d cycles/iteration' % (qd, steady(Sim(L=6, et=True, qd=qd))[0]))
print('    TOTAL over the multi-codeword runs: hazard %d, port %d' % (tot_bad, tot_pc))

# cycle table of one steady iteration (split, L 6, ET 3)
_, _, its, sched = Sim(L=6, et=True, et_lat=3).run([(12, 'max')])
t0, t1 = its[(0, 10)], its[(0, 11)]
rows = {}
for (t, kind, cw, it, r, g, c, b, x, src) in sched:
    rows.setdefault(t, {})[kind] = (it, r, c, x, src)
with open(SCHED_OUT, 'w') as f:
    f.write('# docs/spec/ip1calc.py: one steady iteration (iteration 10 of a 12-iteration codeword, +-12 cycles),\n'
            '# P = Z = 128, storage rel, split order, L 6 (A 3, B 2), ET_LAT 3, Q ring 64.\n'
            '# cycle relative to the first read of the iteration. RD: layer column read-slot(Q) source\n'
            '# shift(the read shifter amount: from LLR = S[r][c], from APP = S[r][c] - S[prev][c] mod Z).\n'
            '# WR: layer column rpos (read slot of the written column; Q read at cycle - 2). [계산]\n')
    f.write('%5s | %-30s | %-22s\n' % ('cyc', 'RD it.layer col slot src shift', 'WR it.layer col rpos'))
    for t in range(t0 - 12, t1 + 12):
        rd = rows.get(t, {}).get('R')
        wr = rows.get(t, {}).get('W')
        rs = ''
        if rd:
            it, r, c, slot, src = rd
            sh = S[r][c] if src == 'LLR' else (S[r][c] - S[prev_layer(r, c)][c]) % Z
            rs = '%2d.%d c%-2d q%-2d %s sh%-3d' % (it, r, c, slot, src, sh)
        ws = ''
        if wr:
            it, r, c, rp, _ = wr
            ws = '%2d.%d c%-2d rpos %d' % (it, r, c, rp)
        f.write('%5d | %-30s | %-22s\n' % (t - t0, rs, ws))
print('    cycle table of one steady iteration -> %s' % os.path.relpath(SCHED_OUT, ROOT))

# ------------------------------------------------------------------------------------------------
print('\n[2] throughput at %.0f MHz (info bits %d per codeword); HP input bound %d beats/codeword (LLR int8, '
      'eta = 1) = %.0f Mbps' % (F_CLK / 1e6, k, IN_BEATS, F_CLK / IN_BEATS * k / 1e6))
print('    lanes P = Z / D; P < Z uses storage abs (strided words, read rotate + write rotate)')
tp = {}
for D in (1, 2, 4):
    P = Z // D
    st = 'rel' if D == 1 else 'abs'
    ci = steady(Sim(D=D, L=6, et=True, store=st))[0]
    ci0 = steady(Sim(D=D, L=6, et=False, store=st))[0]
    evd = Sim(D=D, L=6, et=True, store=st).run([(3, 'et'), (2, 'max'), (4, 'et')])[0]
    bd, pd, _ = check(evd)
    print('    P %3d: cycles/iteration %d (ET off %d, lower bound %d); hazard %d port %d (3-codeword run)' %
          (P, ci, ci0, E * D, bd, pd))
    for N in (1, 2, 3, 4, 5, 6, 8, 10, 15, 20):
        pe = cw_period(Sim(D=D, L=6, et=True, store=st), N, 'et')[0] if N < 20 else None
        pm = cw_period(Sim(D=D, L=6, et=True, store=st), N, 'max')[0]
        tp[(P, N)] = (pe, pm)
print('    %-4s | %-31s | %-31s | %-31s' % ('N', 'P 128: cyc/cw Mbps(dec) Mbps(+in)', 'P 64', 'P 32'))
for N in (1, 2, 3, 4, 5, 6, 8, 10, 15, 20):
    cells = []
    for P in (128, 64, 32):
        pe, pm = tp[(P, N)]
        c = pe if pe is not None else pm
        cells.append('%6d %7.1f %7.1f' % (c, F_CLK / c * k / 1e6, F_CLK / max(c, IN_BEATS) * k / 1e6))
    print('    %-4d | %-31s | %-31s | %-31s' % (N, cells[0], cells[1], cells[2]))
print('    (cyc/cw: ET stop at N, N < 20; N = 20 = limit stop. Mbps(+in) = min(decoder, HP input bound))')
for avg in (3.77, 4.23, 5.52):
    lo, hi = math.floor(avg), math.ceil(avg)
    c = tp[(128, lo)][0] + (avg - lo) * (tp[(128, hi)][0] - tp[(128, lo)][0])
    print('    average iterations %.2f (n2b_results.md 2.4/4.1, ET-A) -> about %.0f cycles/cw -> %.0f Mbps decoder, '
          '%.0f Mbps with the input bound [계산, linear interpolation]' %
          (avg, c, F_CLK / c * k / 1e6, F_CLK / max(c, IN_BEATS) * k / 1e6))

# ------------------------------------------------------------------------------------------------
print('\n[3] ROM (P = Z, storage rel, split order). Per layer and read slot: column, shift when read from the'
      ' LLR buffer (iteration 1, first layer of the column) or from APP (relative), and per write slot: column,'
      ' rpos, other layers of the column with the syndrome relative shift (S[r2][c] - S[r][c]) mod Z')
rd_o, wr_o = orders('split')
for r in range(mb):
    print('ORDER RD %d %s' % (r, ' '.join(str(c) for c in rd_o[r])))
for r in range(mb):
    print('ORDER WR %d %s' % (r, ' '.join(str(c) for c in wr_o[r])))
romw = 0
for r in range(mb):
    ents = []
    for c in rd_o[r]:
        rel = (S[r][c] - S[prev_layer(r, c)][c]) % Z
        ents.append('%d:%s%d/%d' % (c, 'F' if FIRST[c] == r else '', S[r][c], rel))
    print('ROM RD %d %s' % (r, ' '.join(ents)))
for r in range(mb):
    ents = []
    rpos = {c: i for i, c in enumerate(rd_o[r])}
    for c in wr_o[r]:
        oth = ','.join('%d>%d' % (r2, (S[r2][c] - S[r][c]) % Z) for r2 in lay_of[c] if r2 != r)
        ents.append('%d@%d[%s]' % (c, rpos[c], oth))
    print('ROM WR %d %s' % (r, ' '.join(ents)))
print('ROM UNLOAD shift (Z - S[last][c]) mod Z per column: %s' %
      ' '.join(str((Z - S[LAST[c]][c]) % Z) for c in range(nb)))
lw = math.ceil(math.log2(Z))
rd_bits = 7 + 2 * lw + 1          # column, shift first, shift rel, first flag
wr_bits = 7 + 6 + (DV - 1) * (3 + lw) + 2   # column, rpos, others (layer, shift), count
print('    ROM width: read entry %d bit, write entry %d bit, %d entries each -> %d bit (+ unload %d x %d) [계산]'
      % (rd_bits, wr_bits, E, E * (rd_bits + wr_bits), nb, lw))

# ------------------------------------------------------------------------------------------------
print('\n[4] memories (one block word = P lanes per cycle; BRAM36 SDP 512 x 64 without parity, 512 x 72'
      ' with parity [R52]; BRAM count is set by the port width, not the bit count)')


def b36(width, depth, w=64):
    """BRAM36 count for an SDP RAM: width per BRAM w (64 or 72) at depth <= 512, or the narrower
    SDP/TDP aspect (32 x 1024, 16 x 2048, ...) when deeper"""
    best = None
    for ww, dd in ((w, 512), (w // 2, 1024), (w // 4, 2048), (w // 8, 4096)):
        cnt = math.ceil(width / ww) * math.ceil(depth / dd)
        best = cnt if best is None else min(best, cnt)
    return best


qlive = q_live_max(ev6)
QD = 64
for D in (1, 2, 4):
    P = Z // D
    mems = [
        ('LLR buffer (2 codewords)', P * W_CH, 2 * nb * D, 'load writes, iteration-1 first reads'),
        ('APP', P * W_A, nb * D, 'read + write every cycle'),
        ('hard (2 codewords)', P, 2 * nb * D, 'phase-2 write, unload read'),
        ('R edge-wise', P * W_M, E * D, 'read phase 1, write phase 2'),
        ('Q ring (a - R_old, sign a)', P * (W_A + 2), QD, 'EXACT d w_a + 1 bit + old hard 1 bit'),
    ]
    print('    P %d:' % P)
    t64 = t72 = bits = 0
    for name, w, d, use in mems:
        a, b = b36(w, d, 64), b36(w, d, 72)
        t64 += a
        t72 += b
        bits += w * d
        print('      %-26s %5d bit x %4d = %7d bit -> BRAM36 %2d (parity-free) / %2d (with parity)   %s'
              % (name, w, d, w * d, a, b, use))
    print('      %-26s %7d bit -> BRAM36 %d (parity-free) / %d (with parity) of 140' % ('total', bits, t64, t72))
    if D == 1:
        lm = 2 * (W_M - 1) + 6 + 1
        st_bits = mb * Z * lm
        lw_ = Z * lm                     # one layer's state
        cyc_min = min(dc)
        nbr = math.ceil(lw_ / (64 * cyc_min))
        print('      alternative R compressed: per check (f1, f2, idx, sgn) %d bit x %d checks = %d bit; one layer'
              ' = %d bit must be in registers for the whole phase 1 (R_old of every edge), loaded from a state'
              ' RAM during the previous layer (%d cycles): %d BRAM36 x 64 bit -> %d cycles; + edge sign %d bit'
              ' x %d = BRAM36 %d; + 2 x %d FF staging; total BRAM36 %d, saves %d'
              % (lm, mb * Z, st_bits, lw_, cyc_min, nbr, math.ceil(lw_ / (64 * nbr)), Z, E, b36(Z, E), lw_,
                 nbr + b36(Z, E), b36(P * W_M, E * D) - nbr - b36(Z, E)))
        print('        (one layer read in one cycle from LUTRAM: %d bit wide, 8 deep -> %d RAM32M (32 x 6, 4 LUT)'
              ' = %d LUT [추정]: not considered)' % (lw_, math.ceil(lw_ / 6), math.ceil(lw_ / 6) * 4))
        print('      alternative Q ring in LUTRAM: %d bit x %d deep as RAM64M (64 x 3 per 4 LUT) = %d LUT '
              '[추정, Vivado mapping not checked]; saves %d BRAM36' %
              (P * (W_A + 2), QD, math.ceil(P * (W_A + 2) / 3) * 4, b36(P * (W_A + 2), QD)))
        print('      without the old-hard bit (no ET-A/ET-B/hard-change count): Q %d bit -> BRAM36 %d / %d'
              % (P * (W_A + 1), b36(P * (W_A + 1), QD), b36(P * (W_A + 1), QD, 72)))
        print('      Q ring needed: max live %d entries (model, L 6) -> 64 is the next power of two' % qlive)
        print('      for reference: APP ping-pong as two physical RAMs (load and decode both need a write port)'
              ' = 2 x %d = %d BRAM36 instead of LLR buffer %d + APP %d' %
              (b36(P * W_A, nb), 2 * b36(P * W_A, nb), b36(P * W_CH, 2 * nb), b36(P * W_A, nb)))

# ------------------------------------------------------------------------------------------------
print('\n[5] logic')
for P, D in ((128, 1), (64, 2), (32, 4)):
    st = int(math.log2(P))
    rd_m = st * P * W_A + P * W_A           # rotate stages + LLR/APP source select
    wr_m = 0 if D == 1 else st * P * W_A
    print('    P %3d: read shifter %d stages x %d lanes x %d bit + source select = %d mux2; write rotator %d mux2'
          % (P, st, P, W_A, rd_m, wr_m))
for w in (1, W_A):
    print('    Z %d cyclic shift of %d bit: %d mux2' % (Z, w, lw * Z * w))
print('    ET-A incremental syndrome: %d rotators of Z x 1 bit = %d mux2, S register %d bit' %
      (DV - 1, (DV - 1) * lw * Z, mb * Z))

# LUT estimate: assumptions
PH1, FIN, PH2 = (45, 60), (12, 16), (30, 40)       # per lane [추정]
print('\n    LUT estimate [추정], assumptions: LUT6 does one 4:1 mux (two shifter stages), adders 1 LUT/bit;'
      ' per lane: phase 1 (R_old mask, a - R_old 9 bit, sat 7, |Q|, two 6-bit compares, min/idx update,'
      ' sign/par) %d-%d, finalize (f = (3m) >> 2 twice) %d-%d, phase 2 (idx == rpos, f select, sign,'
      ' d + R 10 bit, sat 8, hard delta) %d-%d' % (PH1 + FIN + PH2))
lane_lo, lane_hi = PH1[0] + FIN[0] + PH2[0], PH1[1] + FIN[1] + PH2[1]
for P, D in ((128, 1), (64, 2), (32, 4)):
    st = int(math.log2(P))
    sh = math.ceil((st + 1) / 2) * P * W_A                       # read shifter incl. source select
    wsh = 0 if D == 1 else math.ceil(st / 2) * P * W_A
    syn = (DV - 1) * math.ceil(lw / 2) * Z + 2 * mb * Z + math.ceil(mb * Z / 5)
    unl = math.ceil(lw / 2) * Z if D == 1 else 0
    misc = (250, 600)            # ET-B flags, popcounts (hard changes, unsatisfied checks)
    ctrl = (2500, 4000)          # ROM (~0.4k), scheduler/scoreboard, loader, packer, CSR, two AXI engines
    lo = sh + wsh + P * lane_lo + syn + unl + misc[0] + ctrl[0]
    hi = sh + wsh + P * lane_hi + syn + unl + misc[1] + ctrl[1]
    print('    P %3d: read shifter %5d, write rotator %5d, lanes %5d-%5d, ET-A syndrome %4d, unload rotator %3d,'
          ' misc %d-%d, control/CSR/AXI %d-%d -> total %d-%d LUT (%.0f-%.0f %% of 53,200)' %
          (P, sh, wsh, P * lane_lo, P * lane_hi, syn, unl, misc[0], misc[1], ctrl[0], ctrl[1], lo, hi,
           100 * lo / 53200, 100 * hi / 53200))
ff_lane = (6 + 6 + 6 + 2) + 2 * 19 + (W_A + W_M + (W_A + 2) + (W_A + 2) + W_M + W_A + 2)
print('    FF [추정]: per lane CNU %d + F/P2 %d + pipeline %d = %d -> P 128: %d; syndrome S + snapshot %d; '
      'load staging %d; total about %d' %
      (20, 38, ff_lane - 58, ff_lane, 128 * ff_lane, 2 * mb * Z, Z * W_CH,
       128 * ff_lane + 2 * mb * Z + Z * W_CH + 3000))
print('    DSP: 0 [계산]. Multiplications: NMS f(m) = (m * %d) >> 4 = (m + 2m) >> 2 (shift-add), address'
      ' strides x 9216 / x 1152 / x 8 (shift-add). No runtime multiplier.' % NMS_NUM)
