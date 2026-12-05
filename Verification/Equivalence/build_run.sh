#!/usr/bin/env bash
# Copyright (C) 2026 Vitor Mendes Camilo
# SPDX-License-Identifier: GPL-3.0-only
#
# This file is part of OpenJLS. Available under GPLv3 or a
# commercial license. See LICENSE and README for details.
#

# Netlist equivalence: openjls_top RTL vs its Vivado synthesis netlist (YosysHQ EQY) -> Output/
#
# Usage:  ./build_run.sh        (options in run_lec.py; needs vivado on PATH and the OSS CAD Suite)
set -euo pipefail
cd "$(dirname "$0")"
python3 run_lec.py
