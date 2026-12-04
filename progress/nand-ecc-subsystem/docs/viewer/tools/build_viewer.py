#!/usr/bin/env python3
"""Build docs/viewer/dec_player.html from RTL simulation traces of the decoder core (N4-9 viewer).

Inputs (no arguments; process-privacy rule): for each scene, one run of sim/tests/<test>.cfg in sim/<test>/
  v_vt.txt      viewer trace (+VTRACE, format in the header of the trace block at the end of
                tb/ldpc_dec_core/tb_ldpc_dec_core.sv)
  <label>.log   simulator log of the same run (CYC and STATS lines, TB_RESULT)
and the generated code package rtl/gen/ldpc_code_pkg_<code>.sv (base matrix SHIFT, LAYER_BASE, LAYER_DC,
RD_COL, WR_COL) for the base-matrix grid. The run arguments are copied from the cfg file.
Output: ../dec_player.html (template.html + embedded JSON). With VIEWER_JSON=<file> in the environment the
JSON is also written there (for inspection; nothing is written into the repository besides the HTML).

No decoder arithmetic is done here. Every number in the JSON is a trace value, an index assigned by counting
trace events in order (codeword number = number of codeword starts so far; the k-th iteration end goes with
the k-th et_unit decision and the k-th nunsat, as et_unit answers them in order), a classification by
comparing trace cycles (a read of iteration i >= 2 at or before the decision of iteration i-1 is speculative;
it is dropped if that decision was 'stop'), or a count / sum of trace values. The build fails if a check fails:
  1. every codeword start is a read from the LLR buffer at iteration 1, layer 0, slot 0, parity = number mod 2
  2. per codeword: start, final decision and cw_done cycles == the CYC line of the log
  3. reads, writes, dropped (speculative) reads == the STATS line of the log; TB_RESULT: PASS in the log
  4. iteration ends == decisions == nunsat values; each decision ET_LAT cycles after its iteration end
  5. per codeword: running sum of the writes' hard-change counts (popcount of dlt) == et_unit hchg at
     every decision
  6. result record (Z line) == final decision: iterations, hchg, nunsat of the final iteration,
     ok == (mode none ? synd_zero : stop)
  7. every C line (cnu input) is A-1 cycles after a read, every F line (CNU result) A+1 cycles after the
     last read of a unit; every write's codeword parity / iteration matches a started codeword
"""
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
VIEWER = os.path.dirname(HERE)
PROJECT = os.path.dirname(os.path.dirname(VIEWER))
TEMPLATE = os.path.join(HERE, "template.html")
OUT = os.path.join(VIEWER, "dec_player.html")
PLACEHOLDER = "/*__TRACE_DATA__*/"

SCENES = [
    {"id": "m128", "test": "ldpc_dec_core_m128", "label": "vt_m128",
     "title": "m128 (Z 128, P 128): 상한 3 정지 -> ET-A 4 iteration 정지"},
    {"id": "t8", "test": "ldpc_dec_core_t8", "label": "vt_t8",
     "title": "t8 (Z 8, P 8): ET-A 3 iteration 정지 -> 상한 4 정지"},
]
# field order of the compact records (also embedded in the JSON); steps: one per trace cycle in the window
SCHEMA = {
    "steps": ["c", "go", "new", "ok_new", "ok_sb", "ok_q", "ok_f", "it", "r", "j", "col", "src", "qptr", "llr_av",
              "hd_av", "fbusy", "f_valid", "p_act", "p_wait", "gate_pend", "dec_cnt", "plan", "plan_start",
              "replan", "p2_load", "release_def", "qlive", "qdef", "sb", "busy", "rk", "spec", "drop"],
    "writes": ["k", "it", "r", "col", "rpos", "ndlt", "nh", "amin", "amax", "itlast", "cwfirst", "etfirst", "s"],
    "cin": ["amin", "amax", "aneg", "rmin", "rmax", "s", "rt"],
    "cres": ["f1n", "f1x", "f2n", "f2x", "nsgn", "npar", "s", "rt", "k", "it", "r", "spec", "drop"],
}


def die(msg):
    sys.stderr.write("build_viewer: ERROR: " + msg + "\n")
    sys.exit(1)


def check(cond, msg, report):
    if not cond:
        die(msg)
    report.append("ok   " + msg)


# ------------------------------------------------------------------ inputs
def parse_pkg(path):
    txt = open(path).read()

    def arr(name):
        m = re.search(r"localparam\s+int\s+" + name + r"\s*(\[[^\]]*\]\s*)+=\s*'\{(.*?)\};", txt, re.S)
        if not m:
            die("no %s in %s" % (name, path))
        return [int(x) for x in re.findall(r"-?\d+", m.group(2))]

    def scal(name):
        m = re.search(r"\b" + name + r"\s*=\s*(\d+)", txt)
        return int(m.group(1))
    mb, nb = scal("MB"), scal("NB")
    sh = arr("SHIFT")
    if len(sh) != mb * nb:
        die("SHIFT size")
    return {"MB": mb, "NB": nb, "Z": scal("Z"),
            "shift": [sh[r * nb:(r + 1) * nb] for r in range(mb)],
            "layer_base": arr("LAYER_BASE"), "layer_dc": arr("LAYER_DC"),
            "rd_col": arr("RD_COL"), "wr_col": arr("WR_COL")}


def run_args(test, label):
    txt = open(os.path.join(PROJECT, "sim", "tests", test + ".cfg")).read()
    m = re.search(r'"' + re.escape(label) + r'\|([^|]*)\|', txt)
    if not m:
        die("run %s not in %s.cfg" % (label, test))
    return m.group(1).strip()


def parse_log(path):
    cyc, stats, passed = {}, None, False
    for line in open(path):
        m = re.search(r"CYC cw (\d+) (\S+) mode (\d+) cap (\d+) iters (\d+)\s+(cap|stop): start (\d+) decision (\d+) "
                      r"done (\d+)", line)
        if m:
            cyc[int(m.group(1))] = {"tag": m.group(2), "mode": int(m.group(3)), "itmax": int(m.group(4)),
                                    "iters": int(m.group(5)), "start": int(m.group(7)),
                                    "dec": int(m.group(8)), "done": int(m.group(9))}
        m = re.search(r"STATS codewords (\d+) .*reads (\d+) \(speculative (\d+)\), writes (\d+)", line)
        if m:
            stats = {"cw": int(m.group(1)), "reads": int(m.group(2)), "spec": int(m.group(3)),
                     "writes": int(m.group(4))}
        if "TB_RESULT: PASS" in line:
            passed = True
    return cyc, stats, passed


def parse_trace(path):
    hdr, frames, ev = None, [], {k: [] for k in "YCFWXADNZ"}
    for line in open(path):
        t = line.split()
        if not t:
            continue
        if t[0] == "H":
            hdr = {}
            for kv in t[1:]:
                k, v = kv.split("=", 1)
                hdr[k] = int(v) if re.fullmatch(r"-?\d+", v) else v
        elif t[0] == "K":
            frames.append({"k": int(t[1]), "tag": t[2], "itmax": int(t[3]), "mode": int(t[4])})
        elif t[0] in ev:
            ev[t[0]].append(t[1:])
        else:
            die("unknown trace line: " + line.strip())
    if hdr is None:
        die("no H line in " + path)
    return hdr, frames, ev


# ------------------------------------------------------------------ one scene
def build_scene(sc, report):
    sim = os.path.join(PROJECT, "sim", sc["test"])
    hdr, frames, ev = parse_trace(os.path.join(sim, "v_vt.txt"))
    logcyc, stats, passed = parse_log(os.path.join(sim, sc["label"] + ".log"))
    code = parse_pkg(os.path.join(PROJECT, "rtl", "gen", "ldpc_code_pkg_%s.sv" % hdr["code"]))
    pre = "[%s] " % sc["id"]
    A, ET_LAT, P, NSMP = hdr["A"], hdr["ET_LAT"], hdr["P"], hdr["nsmp"]
    check(passed, pre + "log has TB_RESULT: PASS", report)
    check(hdr["D"] == 1, pre + "P = Z (the grid shows one unit per layer)", report)

    # ---- per-cycle state (Y) and reads
    Y = []
    reads = {}                 # cycle -> read record
    starts = []                # codeword start cycles
    for t in ev["Y"]:
        v = [int(x) for x in t[:28]] + [t[28], t[29], t[30], int(t[31])]
        (c, go, new, okn, oksb, okq, okf, cw, it, r, g, j, col, src, qptr, llrav, hdav, fbusy, fvalid, pact,
         pwait, gpend, deccnt, plan, pstart, replan, p2load, reldef, qlive, qdef, sbm, busy) = v
        Y.append(v)
        if go:
            if new:
                k = len(starts)
                starts.append(c)
                check(src == 1 and it == 1 and r == 0 and j == 0 and cw == k % 2,
                      pre + "codeword %d start at cycle %d: LLR read, iteration 1, layer 0, slot 0, parity %d"
                      % (k, c, k % 2), report)
            k = len(starts) - 1
            reads[c] = {"k": k, "it": it, "r": r, "j": j, "col": col, "src": src, "q": qptr,
                        "last": j == code["layer_dc"][r] - 1}
    ncw = len(starts)
    check(ncw == len(frames), pre + "%d codewords started == %d frames" % (ncw, len(frames)), report)

    def cw_of(parity, c):
        ks = [k for k in range(ncw) if starts[k] <= c and k % 2 == parity]
        if not ks:
            die(pre + "write at cycle %d of parity %d before any start" % (c, parity))
        return ks[-1]

    # ---- writes, iteration ends
    writes, cancels, itend = {}, {}, []
    for t in ev["W"]:
        v = [int(x) for x in t]
        c, cw, it, r, g, col, rpos, ndlt, nh, amin, amax, itlast, cwfirst, etfirst, skip = v[:15]
        k = cw_of(cw, c)
        writes[c] = {"k": k, "it": it, "r": r, "col": col, "rpos": rpos, "ndlt": ndlt, "nh": nh, "amin": amin,
                     "amax": amax, "itlast": itlast, "cwfirst": cwfirst, "etfirst": etfirst, "s": v[15:15 + NSMP]}
        if itlast:
            itend.append((k, it, c))
    for t in ev["X"]:
        v = [int(x) for x in t]
        cancels[v[0]] = {"k": cw_of(v[1], v[0]), "it": v[2], "r": v[3], "col": v[5]}
    aborts = [int(t[0]) for t in ev["A"]]

    # ---- decisions and nunsat, paired with the iteration ends in order
    D = [[int(x) for x in t] for t in ev["D"]]
    N = [[int(x) for x in t] for t in ev["N"]]
    check(len(itend) == len(D) == len(N),
          pre + "iteration ends %d == decisions %d == nunsat %d" % (len(itend), len(D), len(N)), report)
    iters = []
    dec_of = {}
    for (k, it, wl), d, n in zip(itend, D, N):
        check(d[0] == wl + ET_LAT, pre + "cw %d it %d: decision at %d = last write %d + ET_LAT" % (k, it, d[0], wl),
              report)
        rec = {"k": k, "it": it, "we": wl, "dec": d[0], "stop": d[1], "sz": d[2], "etb": d[3], "hchg": d[4],
               "mode": d[5], "ns_t": n[0], "nunsat": n[1]}
        iters.append(rec)
        dec_of[(k, it)] = rec

    # ---- speculative / dropped reads
    nspec = ndrop = 0
    for c, rd in reads.items():
        prev = dec_of.get((rd["k"], rd["it"] - 1))
        rd["spec"] = 1 if (rd["it"] >= 2 and frames[rd["k"]]["mode"] != 0 and (prev is None or c <= prev["dec"])) else 0
        rd["drop"] = 1 if (rd["spec"] and prev is not None and prev["stop"]) else 0
        nspec += rd["spec"]
        ndrop += rd["drop"]

    # ---- per-iteration counts from reads and writes
    for rec in iters:
        k, it = rec["k"], rec["it"]
        rc = sorted(c for c, rd in reads.items() if rd["k"] == k and rd["it"] == it and not rd["drop"])
        wc = sorted(c for c, w in writes.items() if w["k"] == k and w["it"] == it)
        rec.update({"rs": rc[0], "re": rc[-1], "nr": len(rc),
                    "nspec": sum(1 for c in rc if reads[c]["spec"]),
                    "ws": wc[0], "nw": len(wc), "nchg": sum(writes[c]["ndlt"] for c in wc)})
    # dropped iterations (reads of an iteration that never wrote)
    drops = []
    for k in range(ncw):
        dc = sorted(c for c, rd in reads.items() if rd["k"] == k and rd["drop"])
        if dc:
            drops.append({"k": k, "it": reads[dc[0]]["it"], "rs": dc[0], "re": dc[-1], "n": len(dc)})

    # check 5: running hard-change sum == et_unit hchg at each decision
    for k in range(ncw):
        run = 0
        for rec in [x for x in iters if x["k"] == k]:
            run += rec["nchg"]
            check(run == rec["hchg"], pre + "cw %d it %d: sum of write hard changes %d == et_unit hchg %d"
                  % (k, rec["it"], run, rec["hchg"]), report)

    # ---- results
    Z = [[int(x) for x in t] for t in ev["Z"]]
    check(len(Z) == ncw, pre + "%d results for %d codewords" % (len(Z), ncw), report)
    cws = []
    for k, z in enumerate(Z):
        fin = [x for x in iters if x["k"] == k][-1]
        ok_exp = fin["sz"] if frames[k]["mode"] == 0 else fin["stop"]
        check(z[1] == fin["it"] and z[3] == fin["nunsat"] and z[4] == fin["hchg"] and z[2] == ok_exp
              and z[5] == k % 2,
              pre + "cw %d result iters %d ok %d nunsat %d hchg %d == final decision" % (k, z[1], z[2], z[3], z[4]),
              report)
        lc = logcyc.get(k)
        check(lc is not None and lc["start"] == starts[k] and lc["dec"] == fin["dec"] and lc["done"] == z[0]
              and lc["iters"] == z[1] and lc["tag"] == frames[k]["tag"],
              pre + "cw %d start %d decision %d done %d == log CYC line" % (k, starts[k], fin["dec"], z[0]), report)
        cws.append({"k": k, "tag": frames[k]["tag"], "itmax": frames[k]["itmax"], "mode": frames[k]["mode"],
                    "start": starts[k], "dec": fin["dec"], "done": z[0], "iters": z[1], "ok": z[2],
                    "nunsat": z[3], "hchg": z[4], "half": z[5],
                    "why": "stop" if fin["stop"] and fin["it"] < frames[k]["itmax"] else "cap"})
    check(stats is not None and stats["reads"] == len(reads) and stats["writes"] == len(writes)
          and stats["spec"] == ndrop and stats["cw"] == ncw,
          pre + "reads %d, writes %d, dropped speculative reads %d == log STATS" % (len(reads), len(writes), ndrop),
          report)

    # ---- CNU input / result alignment
    cin, cres = {}, {}
    for t in ev["C"]:
        v = [int(x) for x in t]
        c = v[0]
        rd = reads.get(c - (A - 1))
        if rd is None:
            die(pre + "C line at %d without a read at %d" % (c, c - (A - 1)))
        cin[c] = {"amin": v[1], "amax": v[2], "aneg": v[3], "rmin": v[4], "rmax": v[5], "s": v[6:6 + NSMP],
                  "rt": c - (A - 1)}
    report.append("ok   %s%d cnu inputs aligned with reads (t + A - 1)" % (pre, len(cin)))
    for t in ev["F"]:
        c = int(t[0])
        rd = reads.get(c - A - 1)
        if rd is None or not rd["last"]:
            die(pre + "F line at %d not A + 1 after a unit's last read" % c)
        smp = [[int(y) for y in x.split(",")] for x in t[7:7 + NSMP]]
        cres[c] = {"f1n": int(t[1]), "f1x": int(t[2]), "f2n": int(t[3]), "f2x": int(t[4]), "nsgn": int(t[5]),
                   "npar": int(t[6]), "s": smp, "rt": c - A - 1, "k": rd["k"], "it": rd["it"], "r": rd["r"],
                   "spec": rd["spec"], "drop": rd["drop"]}
    report.append("ok   %s%d CNU results aligned with unit last reads (t + A + 1)" % (pre, len(cres)))

    # ---- window and compact per-cycle arrays
    c0 = max(Y[0][0], starts[0] - 3)
    c1 = min(Y[-1][0], Z[-1][0] + 3)
    steps = []
    for v in Y:
        c = v[0]
        if c < c0 or c > c1:
            continue
        rd = reads.get(c)
        steps.append([c, v[1], v[2], v[3], v[4], v[5], v[6], v[8], v[9], v[11], v[12], v[13], v[14], v[15],
                      v[16], v[17], v[18], v[19], v[20], v[21], v[22], v[23], v[24], v[25], v[26], v[27],
                      v[28], v[29], v[30], v[31],
                      rd["k"] if rd else -1, rd["spec"] if rd else 0, rd["drop"] if rd else 0])

    def keyed(d, fields=None):
        # compact form: a record becomes the list of its fields in the order of SCHEMA
        return {str(c): ([x[f] for f in fields] if fields else x) for c, x in d.items() if c0 <= c <= c1}
    ystep = {str(t[0]): 1 for t in steps}
    return {
        "id": sc["id"], "title": sc["title"], "test": sc["test"], "label": sc["label"],
        "args": run_args(sc["test"], sc["label"]), "hdr": hdr, "code": code,
        "c0": c0, "c1": c1, "steps": steps,
        "writes": keyed(writes, SCHEMA["writes"]), "cancels": keyed(cancels), "aborts": aborts,
        "cin": keyed(cin, SCHEMA["cin"]), "cres": keyed(cres, SCHEMA["cres"]), "iters": iters, "drops": drops,
        "cws": cws,
        "n": {"reads": len(reads), "writes": len(writes), "spec": nspec, "drop": ndrop, "steps": len(ystep)},
    }


def main():
    report = []
    data = {"schema": SCHEMA, "scenes": [build_scene(sc, report) for sc in SCENES]}
    js = json.dumps(data, separators=(",", ":"), ensure_ascii=False)
    tpl = open(TEMPLATE, encoding="utf-8").read()
    if tpl.count(PLACEHOLDER) != 1:
        die("template placeholder")
    html = tpl.replace(PLACEHOLDER, js.replace("</", "<\\/"))
    with open(OUT, "w", encoding="utf-8") as f:
        f.write(html)
    jp = os.environ.get("VIEWER_JSON")
    if jp:
        with open(jp, "w") as f:
            f.write(js)
    for line in report:
        print(line)
    print("checks %d, all passed; %s: %d bytes (JSON %d bytes)" % (len(report), os.path.relpath(OUT, PROJECT),
                                                                  len(html.encode()), len(js.encode())))


if __name__ == "__main__":
    main()
