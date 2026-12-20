#!/usr/bin/env python3
# Copyright (C) 2026 Vitor Mendes Camilo
# SPDX-License-Identifier: GPL-3.0-only
#
# This file is part of OpenJLS. Available under GPLv3 or a
# commercial license. See LICENSE and README for details.
#

"""Derive the shaded architecture figure from the plain one.

Boxes tagged "% role=regular" get a light grey fill and "% role=run" a darker one. Hatching is left to
the registers. Labels get a white background.

Usage: screentone.py openjls_arch.tex openjls_arch_screentone.tex
"""
import re
import sys

FILL = {'regular': 'black!5', 'run': 'black!17'}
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
            out += [rf'\path[fill={FILL[r]}] ({x0},{y0}) rectangle ({x1},{y1});'
                    for x0, y0, x1, y1, r in boxes]
    res = '\n'.join(out).replace(r'\begin{document}', KNOCKOUT + r'\begin{document}', 1)
    open(dst, 'w').write(res)


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
