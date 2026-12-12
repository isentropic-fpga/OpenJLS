#!/usr/bin/env python3
# Copyright (C) 2026 Vitor Mendes Camilo
# SPDX-License-Identifier: GPL-3.0-only
#
# This file is part of OpenJLS. Available under GPLv3 or a
# commercial license. See LICENSE and README for details.
#

"""Derive the colour architecture figure from the black-and-white one.

Colour only repeats what line style already encodes, so the figure still reads in grayscale:
regular-mode boxes and wires blue, run-mode orange, context memory green (Okabe-Ito palette).
A wire takes the colour of the mode boxes it runs through; one touching both modes, or tagged
"% role=shared", stays black.

Usage: colorize.py openjls_arch.tex openjls_arch_color.tex
"""
import re
import sys

PREAMBLE = r'''\definecolor{regC}{HTML}{0072B2}\definecolor{regT}{HTML}{56B4E9}
\definecolor{runC}{HTML}{D55E00}\definecolor{runT}{HTML}{E69F00}
\definecolor{ctxC}{HTML}{009E73}
\newcommand{\cbusnet}[3]{%
  \draw[#1, line width=\busW, line join=miter] #2;
  \foreach \s in {#3} {\draw[#1, line width=\busW, line join=miter, -{bus tip}] \s;}
  \draw[white, line width=\busI, line join=miter] #2;
  \foreach \s in {#3} {\draw[white, line width=\busI, line join=miter, shorten >=7bp] \s;}}
'''
TINT = 18
WIRE = {'regular': 'regC', 'run': 'runC'}
TINTC = {'regular': 'regT', 'run': 'runT', 'context': 'ctxC'}
NUM = r'(-?[\d.]+)'
POINT = re.compile(rf'(?<!\+)\({NUM},{NUM}\)')


def boxes_of(lines):
    boxes = []
    for l in lines:
        m = re.search(rf'\({NUM},{NUM}\) rectangle \({NUM},{NUM}\);.*% role=(\w+)$', l)
        if m:
            boxes.append((m.group(5), tuple(map(float, m.group(1, 2, 3, 4)))))
    return boxes


def wire_role(line, boxes):
    """Single mode the wire runs through, sampled every 4bp; None if none or both."""
    roles = set()
    for seg in re.split(r'\}\s*,\s*\{|\}\{', line):
        pts = [tuple(map(float, p)) for p in POINT.findall(seg)]
        for (xa, ya), (xb, yb) in zip(pts, pts[1:] or pts):
            n = max(1, int(max(abs(xb - xa), abs(yb - ya)) / 4))
            for i in range(n + 1):
                x, y = xa + (xb - xa) * i / n, ya + (yb - ya) * i / n
                roles |= {r for r, (x0, y0, x1, y1) in boxes
                          if r in WIRE and x0 - 1.5 <= x <= x1 + 1.5 and y0 - 1.5 <= y <= y1 + 1.5}
    return roles.pop() if len(roles) == 1 else None


def colour_wire(l, c):
    if l.startswith(r'\busnet'):
        return rf'\cbusnet{{{c}}}' + l[len(r'\busnet'):]
    if l.startswith(r'\fill ('):
        return rf'\fill[{c}] (' + l[len(r'\fill ('):]
    if 'ellipse' in l:
        return l.replace('fill=black', f'fill={c}')
    if 'draw=black' in l:
        return l.replace('draw=black', f'draw={c}')
    return l.replace('[wire', f'[wire, draw={c}', 1)


def main(src, dst):
    lines = open(src).read().split('\n')
    boxes = boxes_of(lines)
    out = []
    for l in lines:
        if l.startswith(r'\begin{tikzpicture}'):
            out.append(l)
            out += [rf'\fill[{TINTC[r]}!{TINT}] ({x0:g},{y0:g}) rectangle ({x1:g},{y1:g});'
                    for r, (x0, y0, x1, y1) in boxes]
            continue
        if l.endswith('% role=context'):
            l = l.replace('fill=white', 'fill=none')
        elif l.startswith(r'\draw[ctxwire'):
            l = l.replace('draw=black', 'draw=ctxC') if 'draw=black' in l else l.replace('[ctxwire', '[ctxwire, draw=ctxC', 1)
        elif l.startswith(r'\ctxbusnet'):
            l = r'\cbusnet{ctxC, dash pattern=on 4bp off 2bp}' + l[len(r'\ctxbusnet'):]
        elif m := re.search(r'% heading=(\w+)$', l):
            l = l.replace('modelbl]', f'modelbl, text={WIRE[m.group(1)]}]')
        elif (l.startswith((r'\draw[wire', r'\busnet', r'\fill (')) or 'ellipse' in l and 'fill=black' in l) \
                and not l.endswith('% role=shared'):
            r = wire_role(l, boxes)
            if r:
                l = colour_wire(l, WIRE[r])
        out.append(l)
    res = '\n'.join(out).replace(r'\begin{document}', PREAMBLE + r'\begin{document}', 1)
    open(dst, 'w').write(res)


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
