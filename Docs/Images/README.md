# Images

The brand marks (`openjls-wordmark*`, `isentropic-*`) are generated files. Do not edit them by hand.
They are not covered by the GPL grant on the sources; see the licensing section of the top-level README.

`fmax_vs_size.png`, `util_vs_size.png`, `fmax_vs_bitness.png` and `util_vs_bitness.png` come from the
sweep tooling in `Scripts/`.

`arch/` holds the TikZ source of the architecture figure, laid out for one landscape A4 page. `arch/build.sh`
renders it with grey regular- and run-mode boxes (PDF and PNG) into `build/arch/`; it needs tectonic and pdftoppm.
`OpenJLS_arch.png` is a copy of the render `openjls_arch_screentone.png`.
