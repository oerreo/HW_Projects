"""Cross-check of the ARM baseline expected values against model/tools/fer (host test).

The expected header is produced by tools/gen_expect.c; fer is the model's Monte Carlo simulator. Both use
the frame f = rng_seed(seed ^ (point << 48), f). For every condition the frame errors, undetected frames
and total iterations of the fixed-point and float decoders (and BCH frame errors of hard conditions) must
be equal. No arguments: FC_SUM (exp_nb.sum) and FC_FER (fer outputs, space separated, in condition order:
hard then soft). Exit 0 = PASS.
"""
import os
import sys


def fer_points(path):
    pts = []
    cur = None
    with open(path) as f:
        for line in f:
            t = line.split()
            if not t or t[0].startswith("#"):
                continue
            if t[0] == "pt":
                cur = {"alpha": float(t[1]), "frames": int(t[t.index("frames") + 1]), "d": {}}
                pts.append(cur)
            elif t[0].startswith("d") and t[0][1:].isdigit() and cur is not None:
                d = {"fe": int(t[t.index("fe") + 1]), "undet": int(t[t.index("undet") + 1])}
                if "okh" in t:
                    ok = t[t.index("okh") + 1]
                    ud = t[t.index("udh") + 1]
                    okh = [] if ok == "-" else [int(x) for x in ok.split(",")]
                    udh = [] if ud == "-" else [int(x) for x in ud.split(",")]
                    d["okh"], d["udh"] = okh, udh
                cur["d"][int(t[0][1:])] = d
    return pts


def iters(d, frames, cap):
    """total iterations: ok frames by iterations used, every other frame ran to the cap"""
    s = 0
    n = 0
    for i, (a, b) in enumerate(zip(d["okh"], d["udh"]), start=1):
        s += i * (a + b)
        n += a + b
    return s + cap * (frames - n)


def main():
    conds = []
    with open(os.environ["FC_SUM"]) as f:
        for line in f:
            t = line.split()
            if t and t[0] == "cond":
                conds.append({"name": t[1], "levels": int(t[2]), "alpha": float(t[3]), "nf": int(t[7]),
                              "fix": (int(t[8]), int(t[9]), int(t[10])), "flt": (int(t[11]), int(t[12]), int(t[13])),
                              "nf_bch": int(t[14]), "bch_fe": int(t[15])})
    pts = []
    for p in os.environ["FC_FER"].split():
        pts += fer_points(p)
    bad = 0
    if len(pts) != len(conds):
        print("FERCMP points %d conditions %d" % (len(pts), len(conds)))
        bad += 1
    for c, p in zip(conds, pts):
        fx, fl = p["d"][0], p["d"][1]
        got_fix = (fx["fe"], fx["undet"], iters(fx, p["frames"], 20))
        got_flt = (fl["fe"], fl["undet"], iters(fl, p["frames"], 20))
        ok = abs(c["alpha"] - p["alpha"]) < 1e-9 and p["frames"] == c["nf"] and got_fix == c["fix"] and got_flt == c["flt"]
        line = "FERCMP c=%s frames=%d fix(fe,undet,iters)=%s/%s float=%s/%s" % (c["name"], p["frames"], got_fix, c["fix"], got_flt, c["flt"])
        if c["nf_bch"]:
            b = p["d"].get(2)
            ok = ok and b is not None and b["fe"] == c["bch_fe"] and c["nf_bch"] == p["frames"]
            line += " bch_fe=%s/%s" % (b["fe"] if b else None, c["bch_fe"])
        print(line.replace(", ", ",") + (" PASS" if ok else " FAIL"))
        bad += not ok
    print("FERCMP RESULT: %s" % ("PASS" if bad == 0 else "FAIL"))
    return 0 if bad == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
