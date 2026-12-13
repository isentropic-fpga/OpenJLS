#!/usr/bin/env python3
# Copyright (C) 2026 Vitor Mendes Camilo
# SPDX-License-Identifier: GPL-3.0-only
#
# This file is part of OpenJLS. Available under GPLv3 or a
# commercial license. See LICENSE and README for details.
#

"""Derive the screentone architecture figure from the plain one.

Boxes tagged "% role=regular" get a dot screen and "% role=run" a line screen, matched at about
6-7 % ink so neither mode reads heavier; labels are knocked out of the screen, as paste-up did.

Usage: screentone.py openjls_arch.tex openjls_arch_screentone.tex
"""
import re
import sys

SCREEN = {
    'regular': 'pattern={Dots[distance=3bp, radius=0.4bp]}',
    # opposite angle to the register hatching, half its weight
    'run': 'pattern={Lines[angle=-45, distance=3.4bp, line width=0.25bp]}',
}
KNOCKOUT = r'\tikzset{lbl/.append style={fill=white, inner sep=0.8bp}}' + '\n'
NUM = r'(-?[\d.]+)'


def main(src, dst):
    out = []
    lines = open(src).read().split('\n')
    boxes = [m.groups() for l in lines
             if (m := re.search(rf'\({NUM},{NUM}\) rectangle \({NUM},{NUM}\);.*% role=(\w+)$', l))]
    for l in lines:
        out.append(l)
        if l.startswith(r'\begin{tikzpicture}'):
            out += [rf'\path[{SCREEN[r]}, pattern color=black] ({x0},{y0}) rectangle ({x1},{y1});'
                    for x0, y0, x1, y1, r in boxes]
    res = '\n'.join(out).replace(r'\begin{document}', KNOCKOUT + r'\begin{document}', 1)
    open(dst, 'w').write(res)


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
