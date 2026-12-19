# Images

The brand marks (`openjls-wordmark*`, `isentropic-*`) are generated files. Do not edit them by hand.
They are not covered by the GPL grant on the sources; see the licensing section of the top-level README.

`fmax_vs_size.png`, `util_vs_size.png`, `fmax_vs_bitness.png` and `util_vs_bitness.png` come from the
sweep tooling in `Scripts/`.

`arch/` holds the TikZ source of the architecture figure. `arch/build.sh` renders it plain and with
screentone on the regular- and run-mode boxes (PDF and PNG) into `build/arch/`; it needs tectonic and pdftoppm.
`OpenJLS_arch.png` is a copy of the screentone render, `build/arch/openjls_arch_screentone.png`.
