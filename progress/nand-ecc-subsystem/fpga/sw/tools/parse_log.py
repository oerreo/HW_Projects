"""Parse the UART log of the ARM baseline program (fpga/sw, format in fpga/README.md).

Usage: python3 -I parse_log.py [--csv out.csv] log [log ...]
For every log: takes the last "LDPCBASE BEGIN" .. "LDPCBASE END" block (boot noise and earlier partial
runs are ignored), checks its consistency (kernel ticks sum to the run ticks, CHECK mismatches sum to
RESULT), prints per-condition tables (ms per frame, kernel shares, us per iteration, Mbps) and the Amdahl
inputs of docs/spec/measure.md, and a last line
  PARSE log=<file> result=PASS|FAIL|INCOMPLETE conds=<n> mismatches=<n> errors=<n>
Exit code: 0 all PASS, 1 a log FAILed (program result), 2 a log is INCOMPLETE or inconsistent.
"""
import sys

CHAIN = ["msg", "enc", "chan", "sense", "llr", "dec_init", "dec_iter", "synd"]
READ = ["sense", "llr", "dec_init", "dec_iter", "synd"]
FLT = ["flt_llr", "flt_dec"]
BCH = ["bch_msg", "bch_enc", "bch_chan", "bch_dec", "bch_synd", "bch_bm", "bch_chien", "bch_fix"]
BCH_DEC_STEPS = ["bch_synd", "bch_bm", "bch_chien", "bch_fix"]


def rec(line):
    t = line.strip().split()
    if not t:
        return None, {}
    d = {}
    for x in t[1:]:
        if "=" in x:
            k, v = x.split("=", 1)
            d[k] = v
    return t[0], d


def block(lines):
    start = None
    for i, l in enumerate(lines):
        if l.startswith("LDPCBASE BEGIN"):
            start = i
    if start is None:
        return None, False
    body = []
    for l in lines[start + 1:]:
        if l.startswith("LDPCBASE END"):
            return body, True
        body.append(l)
    return body, False


def parse(path, csv_rows):
    with open(path, errors="replace") as f:
        lines = [l.rstrip("\r\n") for l in f]
    body, complete = block(lines)
    problems = []
    if body is None:
        print("PARSE log=%s result=INCOMPLETE conds=0 mismatches=- errors=- (no BEGIN)" % path)
        return 2
    tps = None
    conds = {}
    order = []
    result = None
    mis_sum = 0
    for l in body:
        k, d = rec(l)
        if k == "CLK":
            tps = int(d["tps"])
        elif k == "COND":
            c = d["c"]
            conds[c] = {"cond": d, "kern": {}, "run": {}, "dec": None, "check": []}
            order.append(c)
        elif k == "KERN" and d.get("c") in conds:
            conds[d["c"]]["kern"][(d["run"], d["k"])] = (int(d["calls"]), int(d["ticks"]))
        elif k == "RUN" and d.get("c") in conds:
            conds[d["c"]]["run"][d["run"]] = (int(d["frames"]), int(d["ticks"]))
        elif k == "DEC" and d.get("c") in conds:
            conds[d["c"]]["dec"] = d
        elif k == "CHECK" and d.get("c") in conds:
            conds[d["c"]]["check"].append(d)
            mis_sum += int(d["mismatches"])
        elif k == "RESULT":
            result = d
    if not complete:
        problems.append("no END line (truncated log)")
    if result is None:
        problems.append("no RESULT line")
    if tps is None:
        problems.append("no CLK line")
        tps = 1
    for c in order:
        x = conds[c]
        for run, names in (("P", CHAIN), ("F", FLT), ("B", BCH_DEC_STEPS)):
            if run not in x["run"]:
                continue
            s = sum(x["kern"].get((run, n), (0, 0))[1] for n in names)
            if s != x["run"][run][1]:
                problems.append("KERN ticks sum %d != RUN %s ticks %d (c=%s)" % (s, run, x["run"][run][1], c))
    if result is not None and int(result["mismatches"]) != mis_sum:
        problems.append("CHECK mismatches sum %d != RESULT %s" % (mis_sum, result["mismatches"]))
    # tables
    print("== %s" % path)
    print("%-4s %-6s %-9s %-9s %-9s %-9s %-9s %-9s %-9s %-9s" % ("cond", "rberE9", "E_ms", "P_ms", "dec%", "us/it", "avg_it",
                                                                "dec_Mbps", "read_Mbps", "flt_ms"))
    for c in order:
        x = conds[c]
        p = x["kern"]
        tot = sum(p.get(("P", n), (0, 0))[1] for n in CHAIN)
        dec = p.get(("P", "dec_init"), (0, 0))[1] + p.get(("P", "dec_iter"), (0, 0))[1]
        e = x["run"].get("E")
        fr = x["run"].get("F")
        dd = x["dec"] or {}
        print("%-4s %-6s %-9s %-9s %-9s %-9s %-9s %-9s %-9s %-9s" % (
            c, x["cond"].get("rber_e9", "-")[:6],
            "%.3f" % (1e3 * e[1] / tps / e[0]) if e else "-",
            "%.3f" % (1e3 * tot / tps / x["run"]["P"][0]) if "P" in x["run"] else "-",
            "%.1f" % (100.0 * dec / tot) if tot else "-",
            dd.get("us_iter", "-"), dd.get("avg_it", "-"), dd.get("dec_mbps", "-"), dd.get("read_mbps", "-"),
            "%.3f" % (1e3 * fr[1] / tps / fr[0]) if fr else "-"))
    print("kernel shares, run P (percent of the LDPC chain)")
    print("%-4s " % "cond" + " ".join("%-8s" % n for n in CHAIN))
    for c in order:
        p = conds[c]["kern"]
        tot = sum(p.get(("P", n), (0, 0))[1] for n in CHAIN)
        if tot:
            print("%-4s " % c + " ".join("%-8.2f" % (100.0 * p.get(("P", n), (0, 0))[1] / tot) for n in CHAIN))
    print("Amdahl inputs: decoder share f of workload A (read path: sense..synd) and B (FER loop: msg..synd)")
    for c in order:
        p = conds[c]["kern"]
        tot = sum(p.get(("P", n), (0, 0))[1] for n in CHAIN)
        rd = sum(p.get(("P", n), (0, 0))[1] for n in READ)
        dec = p.get(("P", "dec_init"), (0, 0))[1] + p.get(("P", "dec_iter"), (0, 0))[1]
        if tot and rd:
            print("  %s f_A=%.4f f_B=%.4f" % (c, dec / rd, dec / tot))
    for c in order:
        b = conds[c]["run"].get("B")
        if b:
            p = conds[c]["kern"]
            print("  %s BCH ms/frame: enc %.3f dec(whole) %.3f steps %s" % (
                c, 1e3 * p.get(("B", "bch_enc"), (0, 0))[1] / tps / b[0], 1e3 * p.get(("B", "bch_dec"), (0, 0))[1] / tps / b[0],
                " ".join("%s=%.3f" % (n[4:], 1e3 * p.get(("B", n), (0, 0))[1] / tps / b[0]) for n in BCH_DEC_STEPS)))
    for c in order:
        for (run, k), (calls, ticks) in sorted(conds[c]["kern"].items()):
            fr = conds[c]["run"].get(run, (1, 0))[0]
            csv_rows.append("%s,%s,%s,%s,%d,%d,%.6f" % (path, c, run, k, calls, ticks, 1e3 * ticks / tps / max(fr, 1)))
    for pr in problems:
        print("PROBLEM %s" % pr)
    if problems:
        st, rc = "INCOMPLETE", 2
    elif result["result"] == "PASS":
        st, rc = "PASS", 0
    else:
        st, rc = "FAIL", 1
    print("PARSE log=%s result=%s conds=%d mismatches=%s errors=%s" % (path, st, len(order),
                                                                     result["mismatches"] if result else "-",
                                                                     result["errors"] if result else "-"))
    return rc


def main(argv):
    csv = None
    if len(argv) >= 2 and argv[0] == "--csv":
        csv, argv = argv[1], argv[2:]
    if not argv:
        print(__doc__)
        return 2
    rows = ["log,cond,run,kernel,calls,ticks,ms_per_frame"]
    rc = 0
    for p in argv:
        rc = max(rc, parse(p, rows))
    if csv:
        with open(csv, "w") as f:
            f.write("\n".join(rows) + "\n")
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
