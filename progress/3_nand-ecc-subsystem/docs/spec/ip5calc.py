#!/usr/bin/env python3
"""IP5 chan_emu structural counts and cycle formulas (docs/spec/ip5_arch.md 4, 7). [계산] only: counts taken from the
RTL structure (rtl/l0/xo_gen.sv, ce_state.sv, ce_tmem.sv, rtl/l1/ce_lane.sv, rtl/l2/chan_emu_core.sv); no LUT mapping.
Output: docs/spec/ip5calc.txt (python3 docs/spec/ip5calc.py > docs/spec/ip5calc.txt)."""

CODES = {'t8': (96, 64), 's32': (2304, 2048), 'm128': (9216, 8192)}
LL = 7  # ce_lane LATENCY


def wps_default(g):
    nw = 2 * g
    return 4 if nw % 4 == 0 else (5 if nw % 5 == 0 else nw)


# ---- GF(2) model of the xoshiro128 linear step (bit masks over the 128 state bits)
def step(s):
    s0, s1, s2, s3 = s
    t = [0] * 9 + s1[:23]                      # s1 << 9 (index = bit)
    s2 = [a ^ b for a, b in zip(s2, s0)]
    s3 = [a ^ b for a, b in zip(s3, s1)]
    s1 = [a ^ b for a, b in zip(s1, s2)]
    s0 = [a ^ b for a, b in zip(s0, s3)]
    s2 = [a ^ b for a, b in zip(s2, t)]
    s3 = [s3[(i - 11) % 32] for i in range(32)]  # rotl 11
    return [s0, s1, s2, s3]


def jump_weights(n):
    s = [[1 << (32 * w + i) for i in range(32)] for w in range(4)]
    for _ in range(n):
        s = step(s)
    return [bin(m).count('1') for w in s for m in w]


def xor_lut6(f):
    """LUT6 count of a balanced f-input XOR tree (each LUT6 = XOR of up to 6 inputs), and its depth"""
    luts, depth = 0, 0
    while f > 1:
        k = (f + 5) // 6
        luts += k
        f = k
        depth += 1
    return luts, depth


print('# IP5 chan_emu structural counts [계산] (ip5calc.py)')
print()
print('## 1. cycles per codeword and latency (formulas of ip5_arch.md 4)')
print('| code | N | NOB | NQB | G | WPS | XL | PL = XL + LL | R | NGR = ceil(N/G) | LAT0 = R + PL + 1 | OFD min (full rate) |')
print('|---|---|---|---|---|---|---|---|---|---|---|---|')
for c, (n, k) in CODES.items():
    for g in (10, 5, 2, 1):
        w = wps_default(g)
        xl = 2 * g // w + 1
        pl = xl + LL
        r = 10 // g
        ngr = -(-n // g)
        # beats in flight at most ceil(PL / R) + level 1 + the group being issued
        ofd = -(-pl // r) + 2
        print(f'| {c} | {n} | {-(-n // 64)} | {-(-n // 10)} | {g} | {w} | {xl} | {pl} | {r} | {ngr} | {r + pl + 1} | {ofd} |')

print()
print('## 2. xo_gen jump matrix J = step^NW (next-state XOR trees)')
print('| NW | ones of J (XOR inputs) | max row | mean row | LUT6 (balanced trees) | max tree depth |')
print('|---|---|---|---|---|---|')
for g in (10, 5, 2, 1):
    nw = 2 * g
    wt = jump_weights(nw)
    lut = sum(xor_lut6(f)[0] for f in wt)
    dep = max(xor_lut6(f)[1] for f in wt)
    print(f'| {nw} | {sum(wt)} | {max(wt)} | {sum(wt) / 128:.1f} | {lut} | {dep} |')

print()
print('## 3. registers and memory per configuration (default WPS, OFD 16)')
print('| G | xo_gen FF (state + stage + words) | lane FF x G | core FF (bit buffer, sideband, FIFO 61 x OFD, control) | total FF | table bits (16,128 x G) | step XOR2 (5 x 32 per step) | adders 32 bit (2 per word) | 32-bit compares (6 per lane) |')
print('|---|---|---|---|---|---|---|---|---|')
for g in (10, 5, 2, 1):
    nw, w = 2 * g, wps_default(g)
    nst = nw // w
    xo = 128 + 128 * (nst - 1) + sum((k + 1) * w * 32 for k in range(nst)) + nw * 32 + nst + 1
    lane = 6 * 32 + 6 * 3 + 6 * 6 + 6 + 1 + 6   # u, s, partial q (6 stages), valid, q out
    xl = nw // w + 1
    pl = xl + LL
    dw = 2 * g + 2
    bw = 64 + g - 1
    ofd = 16
    core = bw + 7 + dw * pl + pl + 61 * ofd + 5 + 4 + 8 + 7 + 128 + 1 + 14 + (6 * g * (10 // g - 1))
    print(f'| {g} | {xo} | {lane} x {g} = {lane * g} | {core} | {xo + lane * g + core} | {16128 * g} | {160 * nw} | {2 * nw} | {6 * g} |')
