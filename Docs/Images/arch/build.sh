#!/usr/bin/env bash
# Copyright (C) 2026 Vitor Mendes Camilo
# SPDX-License-Identifier: GPL-3.0-only
#
# This file is part of OpenJLS. Available under GPLv3 or a
# commercial license. See LICENSE and README for details.
#
# Render the architecture figure, plain and screentone, as PDF and PNG.
# Needs tectonic and pdftoppm (poppler). Usage: build.sh [out_dir], default build/arch.

set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-$here/../../../build/arch}
mkdir -p "$out"

python3 "$here/screentone.py" "$here/openjls_arch.tex" "$out/openjls_arch_screentone.tex"
tectonic --outdir "$out" "$here/openjls_arch.tex"
tectonic --outdir "$out" "$out/openjls_arch_screentone.tex"
for f in openjls_arch openjls_arch_screentone; do
  # 144 dpi = 2 px/bp: whole-bp coordinates keep every 1bp stroke on pixel boundaries
  pdftoppm -png -r 144 -singlefile "$out/$f.pdf" "$out/$f"
done
