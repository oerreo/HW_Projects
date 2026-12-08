"""N2b format tables from fer result files (standard library only, no arguments).
Environment: S_IN (space separated result files), S_CAPS (iteration caps, default "5 10 15 20").
Per point and decoder: FER with 95 % Wilson interval, undetected, average iterations, FER at lower
iteration caps derived from the ok-frame histograms (okh/udh, exact for ET-A/ET-B because the decoder
trajectory does not depend on the cap), and the memory cost [computed] of the fixed-point format.

Cost model (m128: n 9216, 34,944 edges, layer of 35 x 128 = 4,480 edges max, scope.md 4.4):
  APP   2 codewords x n x w_a (ping-pong)
  R     edge-wise: edges x w_m
  Q buf per layer edges x (w_m for aupd 0 | w_a + 1 for aupd 1: the unsaturated APP - R_old)
"""
import math
import os

N, EDGES, LAYER_E = 9216, 34944, 4480


def wilson(k, n, z=1.96):
    if n == 0:
        return (0.0, 0.0)
    p = k / n
    d = 1 + z * z / n
    c = (p + z * z / (2 * n)) / d
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d
    return (max(0.0, c - h), c + h)


def parse(path):
    decs, pts, cur, luts = {}, [], None, {}
    for ln in open(path):
        t = ln.split()
        if not t:
            continue
        if t[0] == '#' and len(t) > 2 and t[1].startswith('dec'):
            decs[int(t[1][3:])] = t[2]
        elif t[0] == '#' and len(t) > 4 and t[1] == 'pt' and t[3].startswith('dec'):
            luts[(t[2], int(t[3][3:]))] = ' '.join(t[5:])
        elif t[0] == 'pt':
            cur = dict(zip(t[0::2], t[1::2]))
            cur['d'] = {}
            pts.append(cur)
        elif t[0].startswith('d') and t[0][1:].isdigit() and cur is not None:
            kv, i = {}, 1
            while i < len(t):
                k = t[i]
                if k in ('cls', 'hist'):
                    n = 3 if k == 'cls' else 6
                    kv[k] = [int(x) for x in t[i + 1:i + 1 + n]]
                    i += 1 + n
                else:
                    kv[k] = t[i + 1]
                    i += 2
            cur['d'][int(t[0][1:])] = kv
    return decs, pts, luts


def fmt_of(spec):
    w = [6, 6, 8]
    aupd = 0
    for tok in spec.split(':'):
        if tok.startswith('w='):
            w = [int(x) for x in tok[2:].split(',')]
        if tok.startswith('aupd='):
            aupd = int(tok[5:])
    return w, aupd


def cost(spec):
    if not (spec.startswith('fix') or spec.startswith('exp')):
        return '-'
    (wc, wm, wa), aupd = fmt_of(spec)
    app = 2 * N * wa
    r = EDGES * wm
    q = LAYER_E * (wa + 1 if aupd else wm)
    return '%d / %d / %d = %d' % (app, r, q, app + r + q)


def cap_fer(d, frames, cap):
    if d.get('okh', '-') == '-':
        return 1.0 if frames else 0.0
    okh = [int(x) for x in d['okh'].split(',')]
    udh = [int(x) for x in d['udh'].split(',')]
    ok = sum(okh[:cap])
    return 1.0 - ok / frames


def main():
    caps = [int(x) for x in os.environ.get('S_CAPS', '5 10 15 20').split()]
    for path in os.environ['S_IN'].split():
        decs, pts, luts = parse(path)
        print('### %s' % path)
        for i in sorted(decs):
            print('- d%d = `%s`, memory bit APP / R / Q = %s [계산]' % (i, decs[i], cost(decs[i])))
        print()
        hdr = '| x | raw BER | dec | frames | FE | FER [95%] | undet | avg it | ' + ' | '.join('FER it<=%d' % c for c in caps) + ' |'
        print(hdr)
        print('|' + '---|' * (8 + len(caps)))
        for p in pts:
            n = int(p['frames'])
            for i in sorted(p['d']):
                d = p['d'][i]
                k = int(d['fe'])
                lo, hi = wilson(k, n)
                capv = ' | '.join('%.2e' % cap_fer(d, n, c) for c in caps)
                print('| %s | %s | d%d | %d | %d | %.2e [%.1e, %.1e] | %s | %s | %s |' % (
                    p['pt'], p['rber_ana'], i, n, k, k / n if n else 0, lo, hi, d['undet'], d['avg_it'], capv))
        if luts:
            print()
            for (pt, i), v in sorted(luts.items()):
                print('- pt %s d%d LUT: %s' % (pt, i, v))
        print()


if __name__ == '__main__':
    main()
