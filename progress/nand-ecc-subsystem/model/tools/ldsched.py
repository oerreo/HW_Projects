# IP1 schedule reference model (hierarchy.md 5, G5): the block-column order of every layer, the ROM
# contents and a cycle-level model of the decoder control with an independent hazard checker.
#
# Moved from docs/spec/ip1calc.py (functions orders, Sim, check, steady, cw_period, q_live_max), with the
# code table passed as an object instead of module globals so that m128, s32 and t8 use the same code.
# The rules R1..R6 and the pipeline constants are unchanged; tools/schedchk.py checks that this module
# reproduces the [1] and [3] values of docs/spec/ip1calc.txt for m128 exactly.
# Standard library only. Imported by tools/romgen.py and tools/schedchk.py (no arguments, no I/O here
# except read_code).


class Code:
    """QC table (model/code/qc_*.txt): mb x nb shifts S[r][c] (-1 = zero block), lifting Z."""

    def __init__(self, path):
        rows = [l.split() for l in open(path) if l.strip() and not l.startswith('#')]
        self.mb, self.nb, self.Z = map(int, rows[0])
        self.S = [list(map(int, r)) for r in rows[1:1 + self.mb]]
        assert len(self.S) == self.mb and all(len(r) == self.nb for r in self.S)
        self.n, self.k = self.nb * self.Z, (self.nb - self.mb) * self.Z
        self.cols = [[c for c in range(self.nb) if self.S[r][c] >= 0] for r in range(self.mb)]
        self.dc = [len(x) for x in self.cols]
        self.E = sum(self.dc)
        self.lay_of = {c: [r for r in range(self.mb) if self.S[r][c] >= 0] for c in range(self.nb)}
        assert all(self.lay_of[c] for c in range(self.nb)), 'column without a layer'
        self.FIRST = {c: self.lay_of[c][0] for c in range(self.nb)}
        self.LAST = {c: self.lay_of[c][-1] for c in range(self.nb)}
        self.DV = max(len(v) for v in self.lay_of.values())
        self.DCMAX = max(self.dc)

    def prev_layer(self, r, c):
        ls = self.lay_of[c]
        return ls[ls.index(r) - 1]           # index -1 wraps to the last layer (previous iteration)

    def table_hash(self):
        """FNV-1a 32 over the shift table, mb x nb int16 little-endian, row-major (ip1_arch.md 8.1
        CODE_HASH)"""
        h = 0x811C9DC5
        for r in range(self.mb):
            for c in range(self.nb):
                v = self.S[r][c] & 0xFFFF
                for b in (v & 0xFF, v >> 8):
                    h ^= b
                    h = (h * 0x01000193) & 0xFFFFFFFF
        return h


def orders(code, mode):
    """(read order, write order) of block columns per layer. 'nat': ascending. 'split' (scope.md D3,
    s1calc.py): read the columns not shared with the previous layer first, write first the columns
    the next layer reads, in the next layer's read order. Phase 2 may emit edges in any order."""
    mb, cols = code.mb, code.cols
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
    """Cycle model of the decoder core control (docs/spec/ip1calc.py, ip1_arch.md 6.2).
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
         unit waits until the previous unit has moved F to P2. F takes the new result at the clock edge
         that ends cycle r_end + A (visible from r_end + A + 1, cnu_lane LAT_RES 2), so the previous unit's
         P2 load (cycle ws_prev - B) must be at or before r_end + A. (N4-4: the bound was one cycle
         looser, r_end + A + 1; it never binds in any schedule here, the outputs are unchanged.)
      R5 ET on: the first write of iteration i + 1 waits for the ET decision of iteration i
         (ET_LAT cycles after its last write). Reads of iteration i + 1 start speculatively; if the
         decision is 'stop' they are dropped and the next codeword starts reading. The first write of
         a new codeword also waits ET_LAT after the previous codeword's last write (its ok flag comes
         from the same syndrome register).
      R6 at the iteration limit there is no speculation: the next codeword starts right away."""

    def __init__(self, code, D=1, L=6, B=2, et_lat=3, qd=64, et=True, store='rel', order='split',
                 enforce=True):
        Z, S = code.Z, code.S
        assert Z % D == 0 and (store == 'abs' or D == 1)
        self.code = code
        self.D, self.L, self.B, self.A = D, L, B, L - 1 - B
        assert self.A >= 1
        self.et_lat, self.qd, self.et, self.store, self.enforce = et_lat, qd, et, store, enforce
        self.rd, self.wr = orders(code, order)
        self.units = []   # per layer, per g: (reads [(c, word, src_first)], writes [(c, word, rpos)])
        for r in range(code.mb):
            per_g = []
            for g in range(D):
                def word(c):
                    return 0 if store == 'rel' else (g + S[r][c]) % D
                reads = [(c, word(c), code.FIRST[c] == r) for c in self.rd[r]]
                rpos = {c: i for i, c in enumerate(self.rd[r])}
                writes = [(c, word(c), rpos[c]) for c in self.wr[r]]
                per_g.append((reads, writes))
            self.units.append(per_g)

    def run(self, cws):
        """cws: list of (iterations N, stop 'et' or 'max'). Returns event log, per-codeword marks,
        iteration start cycles and the schedule list
        (t, 'R'/'W', cw, it, r, g, c, word, slot (R) / rpos (W), src 'LLR'/'APP' (R) or '' (W))."""
        code = self.code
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
        sched = []

        def do_reads(cw, it, r, g, reads, limit=None):
            nonlocal t, qptr
            rend = None
            for j, (c, b, fst) in enumerate(reads):
                need = t
                src = 'LLR' if (it == 1 and fst) else 'APP'
                if limit is not None and src == 'APP' and r != code.FIRST[c] and self.enforce:
                    return None     # speculative read whose producer is a speculative (unwritten) unit:
                                    # the scoreboard holds it until the abort
                if src == 'APP' and self.enforce:
                    need = max(need, sb.get((c, b), -10 ** 9) + 1)              # R1
                slot = qptr % self.qd
                need = max(need, qrd.get(slot, -10 ** 9) - A)                   # R3
                if j == len(reads) - 1:
                    need = max(need, ws_prev - B - A)                           # R4
                if limit is not None and need > limit:
                    return None
                t = need
                if src == 'APP':
                    exp = (cw, it, code.prev_layer(r, c)) if r != code.FIRST[c] else (cw, it - 1, code.LAST[c])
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
                for r in range(code.mb):
                    for g in range(D):
                        reads, writes = self.units[r][g]
                        qbase = qptr
                        rend = do_reads(cw, it, r, g, reads)
                        ws = max(rend + L, we_prev + 1)
                        if r == 0 and g == 0 and last_w_iter is not None and (
                                (self.et and it > 1) or (it == 1 and self.et_lat > 0)):
                            ws = max(ws, last_w_iter + 1 + self.et_lat)          # R5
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
                for r in range(code.mb):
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


# ------------------------------------------------------------------------------------------------
# ROM contents (P = Z, storage rel, split order; ip1calc.txt [3] and ip1_arch.md 5.1, 6.1, 6.4)
def rom(code, order='split'):
    """dict with the read and write ROM entries in entry order (layer base + slot):
      rd: (layer, column, sh_first = S[r][c], sh_rel = (S[r][c] - S[prev][c]) mod Z, first flag)
      wr: (layer, column, rpos, [(other layer, (S[r2][c] - S[r][c]) mod Z) ...] ascending layer)
      base[r], dc[r], unl[c] = (Z - S[LAST[c]][c]) mod Z, rd_order, wr_order"""
    Z, S = code.Z, code.S
    rd_o, wr_o = orders(code, order)
    rd, wr, base = [], [], []
    for r in range(code.mb):
        base.append(len(rd))
        rpos = {c: i for i, c in enumerate(rd_o[r])}
        for c in rd_o[r]:
            rd.append((r, c, S[r][c], (S[r][c] - S[code.prev_layer(r, c)][c]) % Z, int(code.FIRST[c] == r)))
        for c in wr_o[r]:
            oth = [(r2, (S[r2][c] - S[r][c]) % Z) for r2 in code.lay_of[c] if r2 != r]
            wr.append((r, c, rpos[c], oth))
    unl = [(Z - S[code.LAST[c]][c]) % Z for c in range(code.nb)]
    return {'rd': rd, 'wr': wr, 'base': base, 'dc': list(code.dc), 'unl': unl, 'rd_order': rd_o,
            'wr_order': wr_o}


def rom_text(code, order='split'):
    """the ORDER / ROM lines exactly as docs/spec/ip1calc.py prints them in [3]"""
    R = rom(code, order)
    out = []
    for r in range(code.mb):
        out.append('ORDER RD %d %s' % (r, ' '.join(str(c) for c in R['rd_order'][r])))
    for r in range(code.mb):
        out.append('ORDER WR %d %s' % (r, ' '.join(str(c) for c in R['wr_order'][r])))
    for r in range(code.mb):
        ents = ['%d:%s%d/%d' % (c, 'F' if f else '', sf, sr) for (rr, c, sf, sr, f) in R['rd'] if rr == r]
        out.append('ROM RD %d %s' % (r, ' '.join(ents)))
    for r in range(code.mb):
        ents = ['%d@%d[%s]' % (c, rp, ','.join('%d>%d' % o for o in oth)) for (rr, c, rp, oth) in R['wr'] if rr == r]
        out.append('ROM WR %d %s' % (r, ' '.join(ents)))
    out.append('ROM UNLOAD shift (Z - S[last][c]) mod Z per column: %s' % ' '.join(str(x) for x in R['unl']))
    return out
