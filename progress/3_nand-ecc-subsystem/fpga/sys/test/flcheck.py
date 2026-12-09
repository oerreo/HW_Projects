#!/usr/bin/env python3
"""flcheck.py: check fpga/sys/filelist.tcl against the regression's RTL lists (no arguments).

  cd fpga/sys/test && python3 flcheck.py        (or: make flcheck)

For every build (A, F) and code (m128, s32, t8):
  1. the RTL list of filelist.tcl equals RTL_FILES of sim/tests/sys_<a|f>_<code>.cfg (same files, same order);
  2. build A equals the union of sim/tests/ldpc_dec_top_<code>.cfg and ldpc_enc_top_<code>.cfg, build F equals
     sim/tests/fer_top_<code>.cfg (as sets; the module testbench lists of the tops);
  3. no duplicate, every file exists, exactly one code package (gen/ldpc_code_pkg_<code>.sv);
  4. SYS_CODE_Z of filelist.tcl equals Z of the code package;
  5. the shells exist, declare the module named like the file and instantiate the expected top.
The lists of filelist.tcl are read by evaluating it with tclsh (script on stdin, no arguments).
Prints one FLCHECK line per item and "FLCHECK RESULT: PASS|FAIL" (exit status 0 / 1).
"""
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SYS = os.path.dirname(HERE)
PROJ = os.path.normpath(os.path.join(SYS, "..", ".."))
TESTS = os.path.join(PROJ, "sim", "tests")
BUILDS = ("A", "F")
CODES = ("m128", "s32", "t8")
SHELL_TOP = {"ldpc_dec_bd": "ldpc_dec_top", "ldpc_enc_bd": "ldpc_enc_top", "fer_bd": "fer_top"}

n_item = 0
n_fail = 0


def item(name, ok, detail=""):
    global n_item, n_fail
    n_item += 1
    if not ok:
        n_fail += 1
    print("FLCHECK item=%s result=%s%s" % (name, "PASS" if ok else "FAIL", (" " + detail) if detail else ""))


def cfg_rtl(name):
    path = os.path.join(TESTS, name + ".cfg")
    with open(path) as f:
        m = re.search(r'^RTL_FILES="([^"]*)"', f.read(), re.M)
    if not m:
        raise RuntimeError("no RTL_FILES in %s" % path)
    return m.group(1).split()


def tcl_lists():
    """{(build, code): [rtl-relative], ('shell', build): [project-relative], ('z', code): int}"""
    script = ["source filelist.tcl"]
    for b in BUILDS:
        script.append('puts "SHELL %s [join [sys_shell_list %s] { }]"' % (b, b))
        for c in CODES:
            script.append('puts "RTL %s %s [join [sys_rtl_list %s %s] { }]"' % (b, c, b, c))
    script.append('foreach c $SYS_CODES { puts "Z $c [dict get $SYS_CODE_Z $c]" }')
    script.append('puts "CODES $SYS_CODES"')
    p = subprocess.run(["tclsh"], input="\n".join(script) + "\n", cwd=SYS, capture_output=True, text=True)
    if p.returncode != 0:
        raise RuntimeError("tclsh failed: " + p.stderr.strip())
    out = {}
    for line in p.stdout.splitlines():
        w = line.split()
        if w[0] == "RTL":
            out[(w[1], w[2])] = w[3:]
        elif w[0] == "SHELL":
            out[("shell", w[1])] = w[2:]
        elif w[0] == "Z":
            out[("z", w[1])] = int(w[2])
        elif w[0] == "CODES":
            out["codes"] = w[1:]
    return out


def main():
    try:
        L = tcl_lists()
    except Exception as e:  # noqa: BLE001 - report and fail
        item("tcl", False, str(e))
        print("FLCHECK items=%d fail=%d" % (n_item, n_fail))
        print("FLCHECK RESULT: FAIL")
        return 1
    item("codes", L.get("codes") == list(CODES), "filelist=%s" % L.get("codes"))

    for c in CODES:
        for b in BUILDS:
            fl = L[(b, c)]
            sysname = "sys_%s_%s" % (b.lower(), c)
            ref = cfg_rtl(sysname)
            same = fl == ref
            det = "n=%d ref=%s n_ref=%d" % (len(fl), sysname, len(ref))
            if not same:
                det += " only_filelist=%s only_cfg=%s order_differs=%d" % (
                    sorted(set(fl) - set(ref)), sorted(set(ref) - set(fl)), int(set(fl) == set(ref)))
            item("%s_%s_eq_%s" % (b, c, sysname), same, det)

            if b == "A":
                tops = ["ldpc_dec_top_" + c, "ldpc_enc_top_" + c]
            else:
                tops = ["fer_top_" + c]
            union = set()
            for t in tops:
                union |= set(cfg_rtl(t))
            item("%s_%s_eq_union" % (b, c), set(fl) == union,
                 "tops=%s only_filelist=%s only_tops=%s" % (",".join(tops), sorted(set(fl) - union),
                                                            sorted(union - set(fl))))

            missing = [f for f in fl if not os.path.isfile(os.path.join(PROJ, "rtl", f))]
            dups = sorted({f for f in fl if fl.count(f) > 1})
            pk = [f for f in fl if f.startswith("gen/")]
            item("%s_%s_files" % (b, c), not missing and not dups and pk == ["gen/ldpc_code_pkg_%s.sv" % c],
                 "missing=%s dups=%s code_pkg=%s" % (missing, dups, pk))

        with open(os.path.join(PROJ, "rtl", "gen", "ldpc_code_pkg_%s.sv" % c)) as f:
            m = re.search(r"\bZ\s*=\s*(\d+)", f.read())
        z = int(m.group(1)) if m else -1
        item("z_%s" % c, L[("z", c)] == z, "filelist=%d pkg=%d" % (L[("z", c)], z))

    for b in BUILDS:
        for sh in L[("shell", b)]:
            path = os.path.join(PROJ, sh)
            ok = os.path.isfile(path)
            det = sh
            if ok:
                with open(path) as f:
                    t = f.read()
                mod = os.path.splitext(os.path.basename(sh))[0]
                top = SHELL_TOP.get(mod, "?")
                decl = re.findall(r"^module\s+(\w+)", t, re.M)
                inst = re.findall(r"^\s*(\w+)\s*#\s*\(", t, re.M)
                ok = decl == [mod] and inst == [top]
                det += " module=%s inst=%s want=%s" % (decl, inst, top)
            item("shell_%s_%s" % (b, os.path.basename(sh)), ok, det)

    print("FLCHECK items=%d fail=%d" % (n_item, n_fail))
    print("FLCHECK RESULT: %s" % ("PASS" if n_fail == 0 else "FAIL"))
    return 0 if n_fail == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
