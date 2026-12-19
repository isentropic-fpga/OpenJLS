# Copyright (C) 2026 Vitor Mendes Camilo
# SPDX-License-Identifier: GPL-3.0-only
"""Yosys rename script: Vivado FF outputs and OLO RAM ports -> the GHDL (gold) net names.

EQY proves every match it makes, so a wrong rename fails the proof; it cannot make it pass.
Usage: vivado_names.py gold.json gate.json > gate_rename.ys
GHDL layout facts used (probed on small designs): names lowercased; records flattened with the
first field at the LSB; arrays with element 0 at the MSB end; ascending vectors lose their direction.
"""
import json, math, re, sys

# Ascending (0 to N) vectors: GHDL keeps no direction, VHDL index i sits at bit W-1-i
ASCENDING = {"u_byte_stuffer.sskidff", "u_byte_stuffer.sskidpre", "u_byte_stuffer.scountis", "u_byte_stuffer.sff"}


def layout(fields):
    out, o = {}, 0
    for f, w in fields:
        out[f] = (o, w)
        o += w
    return out


def fifo(depth):
    lvl, adr = math.ceil(math.log2(depth + 1)), math.ceil(math.log2(depth))
    return layout([("wrlevel", lvl), ("rdlevel", lvl), ("rdup", 1), ("wrdown", 1), ("wraddr", adr), ("rdaddr", adr)])


# BITNESS 8 widths, printed by GHDL from the elaborated top (A_WIDTH=14 ... SUFFIX_WIDTH=14).
# Other configurations need their own widths; the width check below stops a stale table.
TOKEN = layout([("mode", 3), ("ix", 8), ("ra", 8), ("rb", 8), ("rc", 8), ("q", 9), ("sign", 1), ("ritype", 1),
                ("aq", 14), ("bq", 9), ("cq", 8), ("nq", 7), ("nn", 6), ("errval", 9), ("rierrval", 9), ("k", 4),
                ("rawlen", 5), ("rawval", 14), ("rirunindex", 5)])
RECORDS = {**{f"sreg{i}": TOKEN for i in range(1, 8)},
           "u_line_buffer.fifo_inst.r": fifo(4096), "u_byte_stuffer.fifo_inst.r": fifo(64),
           "u_byte_stuffer.byte_valid_fifo_inst.r": fifo(3)}
ARRAYS = {"u_framer.seoififo": (3, 5)}  # elements, element width

REG = re.compile(r"^(.*)_reg((?:\[[^\]]+\])*)(_inv)?\.Q$")

gold = json.load(open(sys.argv[1]))["modules"]["openjls_top"]
gate = json.load(open(sys.argv[2]))["modules"]["openjls_top"]
gwidth = {n.lower(): len(w["bits"]) for n, w in gold["netnames"].items() if not w.get("hide_name")}
gcase = {n.lower(): n for n in gold["netnames"]}
for rec, lay in RECORDS.items():
    if gwidth.get(rec) != sum(w for _, w in lay.values()):
        sys.exit(f"record layout of {rec} does not match gold width {gwidth.get(rec)}")


def gold_bit(base, idx):
    """(gold wire, bit position) for a Vivado register name, or None."""
    b = base.lower()
    if b in RECORDS and idx and not idx[0].isdigit():
        f = RECORDS[b].get(idx[0].lower())
        if f and (len(idx) == 1 or int(idx[1]) < f[1]):
            return b, f[0] + (int(idx[1]) if len(idx) == 2 else 0)
        return None
    if b in ARRAYS and len(idx) == 2:
        n, w = ARRAYS[b]
        return b, (n - 1 - int(idx[0])) * w + int(idx[1])
    if len(idx) == 2 and f"{b}[{idx[0]}]" in gwidth:  # memory_map'd ring: one wire per word
        return f"{b}[{idx[0]}]", int(idx[1])
    if len(idx) <= 1 and b in gwidth:
        i = int(idx[0]) if idx else 0
        return b, (gwidth[b] - 1 - i) if b in ASCENDING else i
    return None


out, miss, inv = [], [], []
for n in gate["netnames"]:
    m = REG.match(n)
    if not m:
        continue
    idx = re.findall(r"\[([^\]]+)\]", m[2])
    t = gold_bit(m[1], idx)
    if t is None:
        miss.append(n)
        continue
    wire, pos = t
    if m[3]:
        inv.append(n)  # stored inverted: leave unmatched, EQY treats it as internal state
        continue
    out.append(f"rename {n} {gcase.get(wire, wire)}[{pos}]" if gwidth.get(wire, 1) > 1 else f"rename {n} {gcase.get(wire, wire)}")
# Port names: GHDL keeps the top-level case but lowercases the OLO RAM cut ports
gports = {p.lower(): p for p in gold["ports"]}
for n in gate["ports"]:
    g = gports.get(n.lower())
    if g is None:
        sys.exit(f"gate port {n} has no gold port")
    if g != n:
        out.append(f"rename {n} {g}")
print("cd openjls_top\n" + "\n".join(out) + "\ncd ..")
print(f"# renamed {len(out)}, unmapped registers {len(miss)}, inverted (left unmatched) {len(inv)}", file=sys.stderr)
for n in miss + inv:
    print("#  ", n, file=sys.stderr)
