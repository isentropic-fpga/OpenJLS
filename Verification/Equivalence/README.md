# Netlist equivalence

Formal proof that the Vivado synthesis netlist of `openjls_top` computes the same outputs as the RTL, cycle by
cycle, for every input sequence. The checker is [EQY](https://github.com/YosysHQ/eqy) from the OSS CAD Suite.

```sh
./build_run.sh
```

## Method

1. Vivado synthesizes `openjls_top` (`synth_netlist.tcl`) and writes a Verilog funcsim netlist. FSM re-encoding is
   off and the Open Logic RAMs keep their own hierarchy (`keep_ram.xdc`).
2. The RTL side is the GHDL elaboration of `Sources/`, prepared as in the formal suite (`Formal/Common/prep.py`).
   The netlist side uses the Yosys models of the Xilinx primitives.
3. The four Open Logic RAMs are cut out on both sides. Their input ports become outputs that the proof compares,
   their read data becomes free inputs. The RAM clocks are checked separately: each must be `iClk`.
4. `vivado_names.py` maps Vivado register names to RTL names. EQY proves every matched pair, so a wrong mapping
   makes the proof fail; it cannot make it pass.
5. EQY splits the design at matched nets and proves each part. A part sees its inputs as free values, so it can
   fail on input combinations the full design never produces. `amends.eqy` adds the RTL logic that drives those
   inputs to the part. An amend adds RTL context only; it cannot hide a difference.
6. Eight fault-injection checks each invert one LUT in a different block of the netlist. Each must make EQY fail.

## What is proved and its limits

- Configuration: BITNESS 8, 4096 x 4096, OUT_WIDTH 64.
- Uninitialized RTL values (`'U'` before reset) accept any netlist value, as is standard for equivalence checking.
- The netlist is the synthesis result. Implementation steps (opt, place, phys_opt, route) are not covered.
- The RAM contents and behavior are not covered.
- Trusted tools: GHDL with the `prep.py` rewrites, Yosys and its Xilinx cell models, EQY.
