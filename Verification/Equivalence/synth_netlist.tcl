# Copyright (C) 2026 Vitor Mendes Camilo
# SPDX-License-Identifier: GPL-3.0-only
#
# This file is part of OpenJLS. Available under GPLv3 or a
# commercial license. See LICENSE and README for details.
#

# Synthesize openjls_top to a Verilog funcsim netlist for the equivalence check (run_lec.py).
# Env: LEC_SOURCES (ordered VHDL files), LEC_GENERICS ("BITNESS=8 ..."), LEC_XDC. Writes to the cwd.

set PART xczu7eg-fbvb900-1-e

foreach f $::env(LEC_SOURCES) {
  read_vhdl -vhdl2008 $f
}
read_xdc $::env(LEC_XDC)

set GEN {}
foreach g $::env(LEC_GENERICS) {
  lappend GEN -generic $g
}

# FSM re-encoding renames state registers, so the checker could not match them
synth_design -top openjls_top -part $PART -mode out_of_context -fsm_extraction off {*}$GEN

write_verilog -mode funcsim -force [file join [pwd] netlist.v]
puts "DONE: netlist at [file join [pwd] netlist.v]"
