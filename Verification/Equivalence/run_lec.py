# Copyright (C) 2026 Vitor Mendes Camilo
# SPDX-License-Identifier: GPL-3.0-only
"""Equivalence of openjls_top RTL and its Vivado synthesis netlist with YosysHQ EQY, OLO RAMs cut out.

Steps: synthesize, prepare the RTL model, map Vivado register names, run EQY, check output coverage and the
netlist RAM clocks, run fault-injection checks (a LUT inverted must make EQY fail). Writes Output/.
Amend rules (amends.eqy) only add RTL context to a part. If parts fail, rules for their inputs are added and
EQY runs once more; Output/amends.eqy then holds the new rule set and the status is PARTIAL until it is reviewed
into amends.eqy.

Env: LEC_WORK (work dir, default build/equivalence_<time>), LEC_JOBS (default 16), LEC_NETLIST (reuse a netlist).
"""
import datetime, json, os, re, shutil, subprocess as sp, sys, time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "Formal" / "Common"))
from flow import R, S, OSS, ENV, OLO, BASE, ORDER, run  # noqa: E402
from prep import prep  # noqa: E402

GENERICS = {"BITNESS": 8, "MAX_IMAGE_WIDTH": 4096, "MAX_IMAGE_HEIGHT": 4096, "OUT_WIDTH": 64}
TOP_IN = {"iClk", "iRst", "iValid", "iPixel", "iReady", "iImageWidth", "iImageHeight"}
FAULT_MODULES = ["jls_framer", "context_ram", "line_buffer", "byte_stuffer", "a11_2_bit_packer", "a15_a16_encode_run",
                 "a10_compute_k", "openjls_top"]
OUT = HERE / "Output"
W = Path(os.environ.get("LEC_WORK", R / "build" / f"equivalence_{time.strftime('%Y%m%d_%H%M%S')}"))
JOBS = os.environ.get("LEC_JOBS", "16")


def log(*a):
    print(*a, flush=True)


def must(p, what):
    if p.returncode:
        sys.exit(f"{what} failed (exit {p.returncode}):\n{p.stdout[-3000:]}\n{p.stderr[-3000:]}")
    return p


def fill(src, dst, **kv):
    t = (HERE / src).read_text()
    for k, v in kv.items():
        t = t.replace(f"@{k}@", str(v))
    (W / dst).write_text(t)


def synth():
    d = W / "synth"
    d.mkdir()
    srcs = [OLO / f"olo_base_{n}.vhd" for n in ("pkg_array", "pkg_math", "pkg_string", "pkg_logic", "pkg_attribute",
                                                "ram_sdp", "fifo_sync")] + [S / f"{n}.vhd" for n in ORDER]
    env = dict(os.environ, LEC_SOURCES=" ".join(map(str, srcs)), LEC_XDC=str(HERE / "keep_ram.xdc"),
               LEC_GENERICS=" ".join(f"{k}={v}" for k, v in GENERICS.items()))
    p = sp.run(["vivado", "-mode", "batch", "-nojournal", "-source", str(HERE / "synth_netlist.tcl")], cwd=d,
               env=env, capture_output=True, text=True)
    (d / "synth.out").write_text(p.stdout + p.stderr)
    must(p, "Vivado synthesis")
    return d / "netlist.v"


def strip_glbl(src, dst):
    t = src.read_text()
    i = t.find("`ifndef GLBL")
    dst.write_text(t[:i] if i >= 0 else t)


def gold_model():
    rtl = W / "rtl"
    rtl.mkdir()
    for f in S.glob("*.vhd"):
        (rtl / f.name).write_text(prep(f.read_text(), f.name))
    (W / "ghdl_lib").mkdir()
    files = [str(b) for b in BASE[:-1]] + [str(rtl / f"{n}.vhd") for n in ORDER]
    must(run(["ghdl", "-a", "--std=08", "-frelaxed", f"--workdir={W / 'ghdl_lib'}"] + files, W), "GHDL analysis")


def yosys_json(script, out):
    must(run(["yosys", "-q", "-p", f"script {script}; write_json {out}"], W), f"yosys {script}")


def eqy(cfg, name, amends):
    """Run EQY; returns (passed, failed partitions, partition count)."""
    text = (W / cfg).read_text() + "\n" + amends
    (W / f"{name}.eqy").write_text(text)
    p = run(["eqy", "-f", "-j", JOBS, "-d", name, f"{name}.eqy"], W, timeout=4 * 3600)
    (W / f"{name}.out").write_text(p.stdout + p.stderr)
    done = re.findall(r"DONE \((\w+)", p.stdout)
    if not done:
        sys.exit(f"EQY {name} did not finish, see {W / (name + '.out')}")
    failed = sorted(set(re.findall(r"Failed to prove equivalence of partition (\S+)", p.stdout)))
    nparts = len(list((W / name / "partitions").glob("*.sv")))
    missing = len(re.findall(r"(?i)cannot find|no match", p.stdout))
    return done[-1] == "PASS", failed, nparts, missing


def new_amends(run_dir, failed):
    esc = lambda n: re.sub(r"([\[\]\\])", r"\\\1", n)
    rules = []
    for part in failed:
        sv = (W / run_dir / "partitions" / f"{part}.sv").read_text()
        outs = sorted(set(re.findall(r"\\__po_(\S+?)__gold ", sv)))
        ins = sorted(set(re.findall(r"\\__pi_(\S+?) ", sv)))
        ins = [n for n in ins if not n.endswith("__assume") and re.sub(r"\[\d+\]$", "", n) not in TOP_IN
               and not re.search(r"\.i_ram\.rd_data", n)]
        rules += [f"# {part}"] + [f"amend {esc(n)} {esc(outs[0])}" for n in ins]
    return rules


def coverage(run_dir):
    """Every gold output bit must be the output of a proved partition."""
    gold = json.loads((W / "gold.json").read_text())["modules"]["openjls_top"]
    want = set()
    for n, p in gold["ports"].items():
        if p["direction"] != "output" or re.search(r"\.(rd_)?clk$", n):
            continue
        k = len(p["bits"])
        want |= {n} if k == 1 else {f"{n}[{i}]" for i in range(k)}
    got = set()
    for sv in (W / run_dir / "partitions").glob("*.sv"):
        got |= set(re.findall(r"\\__po_(\S+?)__gold ", sv.read_text()))
    ports = {re.sub(r"\[\d+\]$", "", b) for b in want}
    return len(ports), sorted(want - got)


def ram_clocks(ys):
    """The RAM clk ports are left out of the EQY comparison. In the flattened design, every RAM clock must be the
    iClk net and any read clock a constant (synchronous read). Returns (RAM count, problems)."""
    t = (W / ys).read_text()
    flat = W / f"{ys}.flat.json"
    must(run(["yosys", "-q", "-p", t[:t.index("\nflatten\n") + 9] + f"\nwrite_json {flat}"], W), f"flatten {ys}")
    top = json.loads(flat.read_text())["modules"]["openjls_top"]
    clk = top["ports"]["iClk"]["bits"]
    rams = {n: c["connections"] for n, c in top["cells"].items() if c["type"].startswith("olo_base_ram_sdp")}
    bad = []
    for n, con in rams.items():
        k = {p.lower(): b for p, b in con.items()}
        if k.get("clk") != clk:
            bad.append(f"{n}: clk is not iClk")
        if "rd_clk" in k and not all(isinstance(b, str) for b in k["rd_clk"]):
            bad.append(f"{n}: rd_clk is not constant")
    return len(rams), bad


def fault_netlist(netlist, module):
    """Copy of the netlist with the first LUT in <module> inverted (every INIT bit flipped)."""
    t = netlist.read_text()
    a = re.search(rf"\nmodule {module}\b", t).end()
    b = t.index("\nendmodule", a)
    f = re.compile(r"LUT(\d) #\(\s*\.INIT\((\d+)'h([0-9A-F]+)\)\)\s*\n\s*(\S+)").search(t, a, b)
    if not f:
        sys.exit(f"no LUT in module {module}")
    n = int(f[2])
    inv = f"{~int(f[3], 16) & (2**n - 1):0{len(f[3])}X}"
    out = W / f"netlist_fault_{module}.v"
    out.write_text(t[:f.start(3)] + inv + t[f.end(3):])
    return out, f"LUT{f[1]} {f[4]}"


def main():
    W.mkdir(parents=True)
    OUT.mkdir(exist_ok=True)
    for f in OUT.glob("report_status.env"):
        f.unlink()
    log(f"work dir {W}")
    if os.environ.get("LEC_NETLIST"):
        raw = Path(os.environ["LEC_NETLIST"])
    else:
        log("synthesis")
        raw = synth()
    netlist = W / "netlist.v"
    strip_glbl(raw, netlist)
    log("RTL model")
    gold_model()
    ggen = " ".join(f"-g{k}={v}" for k, v in GENERICS.items())
    fill("gold.ys.in", "gold.ys", WORK=W, GHDL_GENERICS=ggen)
    fill("gate.ys.in", "gate.ys", NETLIST=netlist)
    yosys_json("gold.ys", "gold.json")
    yosys_json("gate.ys", "gate.json")
    p = must(run([sys.executable, str(HERE / "vivado_names.py"), "gold.json", "gate.json"], W), "name mapping")
    (W / "gate_rename.ys").write_text(p.stdout)
    log(p.stderr.strip().splitlines()[0])
    fill("openjls.eqy.in", "base.eqy", WORK=W, GATE="gate.ys")

    amends = (HERE / "amends.eqy").read_text()
    log("EQY")
    ok, failed, nparts, missing = eqy("base.eqy", "lec", amends)
    changed = False
    if not ok and failed:
        log(f"{len(failed)} parts failed; adding amend rules for their inputs and running again")
        amends = amends.rstrip("\n") + "\n" + "\n".join(new_amends("lec", failed)) + "\n"
        (OUT / "amends.eqy").write_text(amends)
        changed = True
        ok, failed, nparts, missing = eqy("base.eqy", "lec", amends)
    nports, uncovered = coverage("lec")
    nram, badclk = ram_clocks("gate.ys")
    ngram, gbad = ram_clocks("gold.ys")
    badclk += gbad + ([] if ngram == nram else [f"RAM count gold {ngram}, netlist {nram}"])
    log(f"EQY {'PASS' if ok else 'FAIL'}: {nparts - len(failed)} of {nparts} parts; outputs {nports}, "
        f"uncovered bits {len(uncovered)}; RAM clocks {nram}, wrong {len(badclk)}; amend rules not found {missing}")

    faults = []
    for mod in FAULT_MODULES:
        fn, cell = fault_netlist(netlist, mod)
        fill("gate.ys.in", f"gate_fault_{mod}.ys", NETLIST=fn)
        fill("openjls.eqy.in", f"fault_{mod}.eqy", WORK=W, GATE=f"gate_fault_{mod}.ys")
        log(f"fault-injection check: {mod} {cell} inverted")
        fok, ffailed, _, _ = eqy(f"fault_{mod}.eqy", f"fault_{mod}", amends)
        faults.append((mod, cell, not fok and bool(ffailed)))
        log(f"  {'fails as required' if faults[-1][2] else 'PASSES: check is vacuous'} ({len(ffailed)} parts)")
        shutil.rmtree(W / f"fault_{mod}")

    passed = ok and not uncovered and nram == 4 and not badclk and all(f[2] for f in faults)
    status = "FAIL" if not passed else "PARTIAL" if changed else "PASS"
    src_hash = sp.run(f"cat {R}/Sources/*.vhd | sha256sum | cut -c1-12", shell=True, capture_output=True,
                      text=True).stdout.strip()
    cfg = ", ".join(f"{k} {v}" for k, v in GENERICS.items())
    (OUT / "report_status.env").write_text(
        f'NAME="Netlist equivalence"\nNOTE="RTL vs Vivado synthesis netlist, EQY"\n'
        f'STATUS={status}\nPCT="{100 * (nparts - len(failed)) // max(nparts, 1)}%"\n'
        f'SUMMARY="{nparts - len(failed)} of {nparts} parts"\n'
        f'DETAIL="{cfg}; OLO RAMs cut out. {nports} outputs covered. '
        f'{sum(f[2] for f in faults)} of {len(faults)} fault-injection checks fail as required."\n'
        f'DATE="{datetime.datetime.now().astimezone().isoformat(timespec="seconds")}"\nSOURCES_HASH={src_hash}\n')
    for b in badclk:
        log("RAM clock: " + b)
    if uncovered:
        log("uncovered output bits: " + " ".join(uncovered[:20]))
    if changed:
        log(f"amend rules changed: review and copy {OUT / 'amends.eqy'} to {HERE / 'amends.eqy'}")
    log(f"{status}, status in {OUT / 'report_status.env'}")
    sys.exit(0 if status == "PASS" else 1)


if __name__ == "__main__":
    main()
