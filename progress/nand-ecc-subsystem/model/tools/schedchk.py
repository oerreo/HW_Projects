# make test: schedule reference model (tools/ldsched.py, G5) against docs/spec/ip1calc.txt, and on the
# other code tables. No arguments; run from model/:  python3 -I -B tools/schedchk.py
#   1. m128: the [1] schedule section (every table line, the ET latency sweep, the negative control, the
#      multi-codeword table, the Q ring lines) is printed again with ldsched and must equal the text in
#      docs/spec/ip1calc.txt line by line (the model was moved, the numbers must not change: 273 cycles
#      per iteration, 276 with ET, hazard 0).
#   2. m128: the [2] cycles-per-iteration lines for P 128 / 64 / 32 (abs storage for P < Z).
#   3. m128: the [3] ORDER / ROM lines from ldsched.rom_text equal ip1calc.txt, and the generated text
#      ../rtl/gen/ldpc_rom_m128.txt (tools/romgen.py) carries the same lines.
#   4. s32, t8: split order steady state, multi-codeword mixed sequence, P = Z / 2, hazard 0, port 0;
#      cycles per iteration = edges (ET off) and edges + ET_LAT (ET on); the closed forms of
#      ip1_arch.md 6.5 (ET stop: cyc N + L + last-layer writes + ET_LAT - 3, limit stop: cyc N)
#      generalised and compared with the model; negative control (scoreboard off) must not pass silently.
# Prints one line per item and "TOTAL items N, failed F, PASS|FAIL".
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ldsched  # noqa: E402

REF = '../docs/spec/ip1calc.txt'
n_items = n_fail = 0


def item(name, ok, detail):
    global n_items, n_fail
    n_items += 1
    n_fail += 0 if ok else 1
    print('%-4s %-34s %s' % ('ok' if ok else 'FAIL', name, detail))
    sys.stdout.flush()


def section(lines, head, nxt):
    i = next(k for k, l in enumerate(lines) if l.startswith(head))
    j = next((k for k in range(i + 1, len(lines)) if lines[k].startswith(nxt)), len(lines))
    return lines[i:j]


def sched_section(code):
    """docs/spec/ip1calc.py [1], same statements on ldsched"""
    E = code.E
    out = []
    p = out.append
    p('[1] schedule (P = Z = %d, storage rel, B = 2, Q ring 64, model rules R1..R6 in the class doc)' % code.Z)
    p('    hazard = reads that see a different version than the golden layered order; port = cycles with'
      ' two reads or two writes on one memory')
    p('    %-6s %-3s %-4s %-7s | %-9s %-7s %-6s %-5s | %s' %
      ('order', 'L', 'ET', 'ET_LAT', 'cyc/iter', 'stall', 'hazard', 'port', 'note'))
    for order in ('split', 'nat'):
        for L in (4, 5, 6, 7, 8, 9, 10):
            for et, lat in ((False, 0), (True, 3)):
                sim = ldsched.Sim(code, L=L, et=et, et_lat=lat, order=order)
                cyc, ev, marks, its = ldsched.steady(sim)
                bad, pc, _ = ldsched.check(ev)
                p('    %-6s %-3d %-4s %-7s | %-9d %-7d %-6d %-5d |' %
                  (order, L, 'on' if et else 'off', lat if et else '-', cyc, cyc - E, bad, pc))
    p('    lower bound (one block word per cycle): %d cycles/iteration' % E)
    p('')
    p('    ET decision latency sweep (split, L 6): ET_LAT -> cycles/iteration')
    p('    ' + ', '.join('%d -> %d' % (lat, ldsched.steady(ldsched.Sim(code, L=6, et=True, et_lat=lat))[0])
                          for lat in range(0, 7)))
    p('')
    p('    negative control (checker sensitivity): scoreboard R1 disabled, schedule otherwise the same')
    for order, L, et in (('nat', 6, False), ('split', 6, False), ('split', 8, False), ('split', 6, True),
                         ('split', 12, False), ('split', 16, False)):
        sim = ldsched.Sim(code, L=L, et=et, order=order, enforce=False)
        ev, marks, its, _ = sim.run([(6, 'max')])
        bad, pc, fb = ldsched.check(ev)
        cyc2 = ldsched.steady(ldsched.Sim(code, L=L, et=et, order=order, enforce=True))[0]
        p('    %-5s L %-2d ET %-3s: hazards seen by the checker without R1 = %d (with R1: %d cycles/iteration)%s'
          % (order, L, 'on' if et else 'off', bad, cyc2,
             ('  first: t %d %s %s want %s got %s' % fb) if fb else ''))
    p('')
    p('    multi-codeword runs (split, L 6, ET_LAT 3): per-codeword period (start to next start), '
      'latency (start to ET decision)')
    p('    %-3s | %-22s | %-22s | %s' % ('N', 'stop by ET at N', 'stop at limit N', 'hazard/port all runs'))
    tot_bad = tot_pc = 0
    for N in (1, 2, 3, 4, 5, 6, 8, 10, 15, 20):
        pe, le, b1, p1 = ldsched.cw_period(ldsched.Sim(code, L=6, et=True), N, 'et')
        pm, lm, b2, p2 = ldsched.cw_period(ldsched.Sim(code, L=6, et=True), N, 'max')
        tot_bad += b1 + b2
        tot_pc += p1 + p2
        p('    %-3d | period %5d lat %5d | period %5d lat %5d | %d/%d' % (N, pe, le, pm, lm, b1 + b2, p1 + p2))
    mix = [(3, 'et'), (1, 'et'), (20, 'max'), (2, 'et'), (5, 'et'), (4, 'max'), (1, 'max'), (7, 'et')]
    ev, marks, _, _ = ldsched.Sim(code, L=6, et=True).run(mix)
    bm, pm_, _ = ldsched.check(ev)
    p('    mixed sequence %s: hazard %d, port %d' % (mix, bm, pm_))
    tot_bad += bm
    tot_pc += pm_
    cyc6, ev6, _, _ = ldsched.steady(ldsched.Sim(code, L=6, et=True))
    p('    Q ring: max live entries %d (ring 64)' % ldsched.q_live_max(ev6))
    for qd in (40, 48, 64):
        p('      ring %d -> %d cycles/iteration' % (qd, ldsched.steady(ldsched.Sim(code, L=6, et=True, qd=qd))[0]))
    p('    TOTAL over the multi-codeword runs: hazard %d, port %d' % (tot_bad, tot_pc))
    return out


def main():
    ref = [l.rstrip('\n') for l in open(REF)]
    m128 = ldsched.Code('code/qc_m128.txt')
    # 1. [1]
    want = [l for l in section(ref, '[1] schedule', '    cycle table of one steady iteration')]
    while want and want[-1] == '':
        want.pop()
    got = sched_section(m128)
    diff = [(i, a, b) for i, (a, b) in enumerate(zip(want, got)) if a != b]
    item('sched m128 [1] = ip1calc.txt', not diff and len(want) == len(got),
         '%d lines compared (split 273/276 cycles per iteration, hazard 0, port 0, ET sweep, negative control,'
         ' multi-codeword table); differing %d%s' %
         (len(want), len(diff) + abs(len(want) - len(got)), (' first: %r vs %r' % diff[0][1:]) if diff else ''))
    # 2. [2] cycles per iteration
    want2 = [l for l in section(ref, '[2] throughput', '[3] ROM') if l.startswith('    P ') and 'cycles/iteration' in l]
    got2 = []
    for D in (1, 2, 4):
        P = m128.Z // D
        st = 'rel' if D == 1 else 'abs'
        ci = ldsched.steady(ldsched.Sim(m128, D=D, L=6, et=True, store=st))[0]
        ci0 = ldsched.steady(ldsched.Sim(m128, D=D, L=6, et=False, store=st))[0]
        evd = ldsched.Sim(m128, D=D, L=6, et=True, store=st).run([(3, 'et'), (2, 'max'), (4, 'et')])[0]
        bd, pd, _ = ldsched.check(evd)
        got2.append('    P %3d: cycles/iteration %d (ET off %d, lower bound %d); hazard %d port %d (3-codeword run)' %
                    (P, ci, ci0, m128.E * D, bd, pd))
    item('sched m128 [2] P 128/64/32', want2 == got2 and len(want2) == 3,
         '; '.join(l.strip().split(';')[0] for l in got2))
    # 3. [3] ROM lines
    want3 = [l for l in ref if l.startswith('ORDER ') or l.startswith('ROM ')]
    got3 = ldsched.rom_text(m128)
    gen = [l.rstrip('\n') for l in open('../rtl/gen/ldpc_rom_m128.txt') if not l.startswith('#')]
    item('sched m128 [3] ROM = ip1calc.txt', want3 == got3 and gen == got3,
         '%d ORDER/ROM lines (read/write order, shifts, rpos, syndrome shifts, unload) equal ip1calc.txt and'
         ' rtl/gen/ldpc_rom_m128.txt: %s / %s' % (len(want3), want3 == got3, gen == got3))
    # 4. other codes
    for name in ('s32', 't8'):
        code = ldsched.Code('code/qc_%s.txt' % name)
        gen = [l.rstrip('\n') for l in open('../rtl/gen/ldpc_rom_%s.txt' % name) if not l.startswith('#')]
        c_off = ldsched.steady(ldsched.Sim(code, L=6, et=False))
        c_on = ldsched.steady(ldsched.Sim(code, L=6, et=True))
        b0, p0, _ = ldsched.check(c_off[1])
        b1, p1, _ = ldsched.check(c_on[1])
        mix = [(3, 'et'), (1, 'et'), (20, 'max'), (2, 'et'), (5, 'et'), (4, 'max'), (1, 'max'), (7, 'et')]
        bm, pm, _ = ldsched.check(ldsched.Sim(code, L=6, et=True).run(mix)[0])
        bd, pd, _ = ldsched.check(ldsched.Sim(code, D=2, L=6, et=True, store='abs').run([(3, 'et'), (2, 'max'), (4, 'et')])[0])
        # closed forms (ip1_arch.md 6.5 for m128: 276 N + 40 and 276 N) on this code
        rd_o, wr_o = ldsched.orders(code, 'split')
        cyc = c_on[0]
        tail = 6 + len(wr_o[code.mb - 1]) + 3 - 3
        cf = True
        pers = []
        for N in (1, 2, 5):
            pe, le, _, _ = ldsched.cw_period(ldsched.Sim(code, L=6, et=True), N, 'et')
            pmx, lmx, _, _ = ldsched.cw_period(ldsched.Sim(code, L=6, et=True), N, 'max')
            cf &= pe == cyc * N + tail and pmx == cyc * N and le == cyc * N + tail
            pers.append('N %d: %d/%d' % (N, pe, pmx))
        # s32 has the m128 base matrix (Z 32): no stall, the m128 closed forms must hold. t8 (4 x 12, every
        # layer shares columns with the previous one) stalls on the scoreboard; only hazard / port 0 and
        # the ROM are required there, the cycle values are reported.
        strict = name == 's32'
        neg, _, _ = ldsched.check(ldsched.Sim(code, L=6, et=True, enforce=False).run([(6, 'max')])[0])
        ok = (gen == ldsched.rom_text(code) and b0 + p0 + b1 + p1 + bm + pm + bd + pd == 0 and
              (not strict or (c_off[0] == code.E and c_on[0] == code.E + 3 and cf)))
        item('sched %s' % name, ok,
             'E %d: cycles/iteration %d (ET off) %d (ET on), periods ET/limit stop %s, closed forms ET stop %d N + %d,'
             ' limit stop %d N: %s%s;'
             ' hazard/port steady %d/%d %d/%d, mixed %d/%d, P = Z/2 %d/%d; ROM text = rtl/gen: %s; without the'
             ' scoreboard (ET on) hazard %d' %
             (code.E, c_off[0], c_on[0], ', '.join(pers), cyc, tail, cyc, cf, '' if strict else ' (not required)', b0, p0, b1, p1, bm, pm, bd, pd,
              gen == ldsched.rom_text(code), neg))
    print('TOTAL items %d, failed %d, %s' % (n_items, n_fail, 'FAIL' if n_fail else 'PASS'))
    return 1 if n_fail else 0


if __name__ == '__main__':
    sys.exit(main())
