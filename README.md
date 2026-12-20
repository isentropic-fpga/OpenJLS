<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/Images/openjls-wordmark-dark.svg">
  <img alt="OpenJLS" src="Docs/Images/openjls-wordmark.svg" width="320">
</picture>

[![RTL](https://img.shields.io/badge/RTL-VHDL--93-1f6feb)](Sources/)
[![standard](https://img.shields.io/badge/JPEG--LS-ISO%2FIEC_14495--1-8a2be2)](https://www.itu.int/rec/T-REC-T.87)
[![verification](https://img.shields.io/badge/verification-report-0969da)](https://isentropic-fpga.github.io/OpenJLS/)

OpenJLS is an open, openly verified JPEG-LS encoder IP core for FPGAs - the open alternative to closed, commercial JPEG-LS cores, for teams who want to audit the RTL and evaluate before they buy.

It implements the JPEG-LS standard (ISO/IEC 14495-1 / ITU-T T.87), a low-complexity lossless image codec reaching ~1.6:1 on natural photographs. Every release is checked byte-exact against an independent reference encoder on silicon, at RTL and on a post-synthesis subset: 5659 corpus images at 8–16 bits, each encoded from reset, plus 6000 same-size images streamed with no reset between them (11659 encodes on silicon, 11575 at RTL). Formal proofs cover the control logic, the T.87 arithmetic and the bit/byte streams.

OpenJLS reaches ~430 MHz with 12-bit pixels on a Xilinx UltraScale+ ZU7EG (the MPSoC family used in onboard processors such as the Xiphos Q8), processing one pixel per clock (~430 Mpixel/s) for ~6.7k LUTs and no external memory; 8-bit reaches ~460 MHz and 16-bit ~410 MHz. It handles single-component (grayscale) data, so a multi-band sensor instantiates one compressor per band - resource usage is low enough that all bands run in parallel cheaply.

The RTL is vendor-neutral by construction (plain VHDL-1993 on open-logic memory primitives, which are VHDL-2008) and builds in any synthesis tool; the figures above were characterized on Xilinx.

---

## Resources

- **[Product page](https://isentropic.com.br/openjls)**
- **[Datasheet (PDF)](Docs/datasheet/openjls_datasheet.pdf)**
- **[Verification report](https://isentropic-fpga.github.io/OpenJLS/)**
- **[Interface & integration](#interface)**
- **[Licensing](#licensing)**
- **[Demos](https://github.com/isentropic-fpga/OpenJLS-Demos)**

---

## Features

| | |
|---|---|
| **Standard** | JPEG-LS<sup>1</sup> |
| **Compression** | Lossless |
| **Compression ratio** | ~1.6:1<sup>2</sup> |
| **Components** | Grayscale |
| **Pixel depth** | 8–16 bit<sup>3</sup> |
| **Image size** | Up to ~64k × 64k px<sup>4</sup> |
| **Throughput** | 1 pixel / clock |
| **Latency** | 15 cycles |
| **f<sub>max</sub>** | ~430 MHz<sup>5</sup> |
| **Interface** | Ready/valid stream<sup>6</sup> |
| **Memory** | On-chip only<sup>7</sup> |
| **Resources** | 5.7–8.3k LUT, 2.2–2.9k FF<sup>8</sup> |
| **Portability** | Vendor-agnostic VHDL |

<sub>
<sup>1</sup> ISO/IEC 14495-1, ITU-T T.87.<br>
<sup>2</sup> Aggregate over the 240 natural photographs of the test corpus; content-dependent.<br>
<sup>3</sup> Set by the <code>BITNESS</code> generic.<br>
<sup>4</sup> Nominally 65535 × 65535 (64k − 1), the largest value that fits the 2-byte dimension fields.<br>
<sup>5</sup> 12-bit, Xilinx <code>xczu7eg-1</code>.<br>
<sup>6</sup> AXI4-Stream and Avalon-ST compatible.<br>
<sup>7</sup> One image row; no external RAM.<br>
<sup>8</sup> Across 8–16 bit, plus block RAM that scales with image width and pixel depth.
</sub>

---

## Architecture

![OpenJLS Architecture](Docs/Images/OpenJLS_arch.png)

OpenJLS follows the JPEG-LS encoding pipeline:

1. **Gradient computation** — local gradients from causal pixel neighbors (a, b, c, d)
2. **Context modeling** — gradient quantization into 365 contexts
3. **Prediction** — MED (Median Edge Detector) with per-context bias correction
4. **Encoding** — adaptive Golomb-Rice coding for regular mode, run-length encoding for uniform regions
5. **Bitstream packing** — bit packing, byte stuffing and framing (header and markers) into an ISO/IEC 14495-1 stream

**Flow control** drives every stage's clock enable, stalling the pipeline only when the byte stuffer's buffer fills. It also starts the framer on each image's first pixel and limits images in flight to three.

**Context memory** holds A, B, C, N and Nn for each context. A token reads it in S2 and receives the data in S4, but the BRAM word is wrong if the context hasn't been used yet in this image, or if a token up to four positions ahead just updated it. Per-context init flags handle the first case, so the memory resets at end of image without rewriting the RAM. In the second, the memory forwards writes from tokens two, three and four positions ahead, while a token one position ahead is still in S5, so its update comes from there.

**Regular-mode prediction** runs four parallel chains, because the correct C[Q] comes too late in the cycle to select first. Chain D takes the BRAM word. Chain C takes S5's C[Q] on a match with the token ahead, otherwise the memory's alternative (Alt.) word: the init value or a forwarded write. Chains P and M take S5's C[Q] + 1 and - 1, covering A.13's possible results; the ±1 is folded into their clip bounds, and a C[Q] already at MAX_C or MIN_C stays on chain C. The final select picks one chain's result just before Reg4.

The hardware architecture is based on the optimizations in Mert's [*Key Architectural Optimizations for Hardware Efficient JPEG-LS Encoder*](https://www.researchgate.net/publication/331795298_Key_Architectural_Optimizations_for_Hardware_Efficient_JPEG-LS_Encoder), reworked into a vendor-agnostic, fully pipelined VHDL core.

[`Docs/Requirements.md`](Docs/Requirements.md) is the **source of truth** for the RTL: the code segments and written requirements taken **verbatim from ISO/IEC 14495-1 (ITU-T T.87)**. Source files under [`Sources/`](Sources/) are named after the segments they implement — some combine several, e.g. `A6_A7_prediction_error.vhd` — alongside the line buffer, context RAM, byte stuffer and framer.

---

## Interface

The core is a single entity, `openjls_top`, configured by generics and driven through a pixel-in / bitstream-out streaming interface.

### Generics

| Generic | Range | Description |
|---|:--:|---|
| `BITNESS` | 8–16 | Pixel bit depth. |
| `MAX_IMAGE_WIDTH` | 4–65535 | Largest image width supported; sets the on-chip line-buffer depth. |
| `MAX_IMAGE_HEIGHT` | 1–65535 | Largest image height supported. |
| `OUT_WIDTH` | 48–1024 | Output data-bus width in bits (multiple of 8). |

### Ports

The streaming ports use a plain **ready/valid handshake**; the *AXIS* column gives the 1:1 AXI4-Stream signal mapping for that ecosystem (Avalon-ST maps the same way at `readyLatency = 0`).

| Port | Dir | Width | AXIS | Role |
|---|:--:|---|:--:|---|
| `iClk` | in | 1 | — | Clock; whole core is synchronous to its rising edge. |
| `iRst` | in | 1 | — | Synchronous reset, active high. Also latches the image dimensions (see below). |
| `iImageWidth` | in | 16 | — | Image width in pixels (configuration). |
| `iImageHeight` | in | 16 | — | Image height in pixels (configuration). |
| `iValid` | in | 1 | `TVALID` | Input pixel valid. |
| `iPixel` | in | `BITNESS` | `TDATA` | Input pixel. |
| `oReady` | out | 1 | `TREADY` | Input ready. |
| `oData` | out | `OUT_WIDTH` | `TDATA` | Output bitstream beat. |
| `oValid` | out | 1 | `TVALID` | Output valid. |
| `oKeep` | out | `OUT_WIDTH/8` | `TKEEP` | Valid-byte mask on the final beat. |
| `oLast` | out | 1 | `TLAST` | End of image. |
| `iReady` | in | 1 | `TREADY` | Output ready / downstream backpressure. |

### Integration notes

- **Pixel stream** — unsigned pixels in raster scan order, one per `iValid and oReady`; `oReady` drops only under output backpressure.
- **Dimensions** — `MAX_IMAGE_*` generics size the hardware; `iImageWidth`/`iImageHeight` pick each image's size at run time and latch only while `iRst` is high. Reset on a size change; same-size images run back-to-back. `0` or out-of-range selects the maximum.
- **No input end-of-frame** — end-of-image comes from the dimensions; the output marks it with `oLast` and `oKeep`.

Timing, reset sequencing, latency and an instantiation example are in the [datasheet](Docs/datasheet/openjls_datasheet.pdf).

### Xilinx IP cores

Three pre-packaged Vivado IPs:

| IP Catalog name | Interfaces |
|---|---|
| OpenJLS Encoder (Native) | Plain ready/valid |
| OpenJLS Encoder (AXI4-Stream) | AXI-Stream for the data, native pins for control |
| OpenJLS Encoder (AXI4-Stream + AXI4-Lite) | AXI-Stream for the data, AXI-Lite for control |

Add [`Sources/Xilinx/ip_repo/`](Sources/Xilinx/ip_repo/) to the project's IP repositories; the cores appear in the IP Catalog.

#### AXI4-Lite register map

The AXI4-Lite variant replaces the native control pins with a register bank (32-bit registers, word-aligned offsets):

| Offset | Name | Access | Contents |
|---|---|---|---|
| `0x00` | ID | RO | ASCII `"OJLS"` (`0x4F4A4C53`) |
| `0x04` | VERSION | RO | `0x00MMmmpp` (major/minor/patch) |
| `0x08` | CAPS | RO | `[7:0]` `BITNESS`, `[15:8]` output bytes per beat (`OUT_WIDTH`/8) |
| `0x0C` | MAXDIM | RO | `[15:0]` `MAX_IMAGE_WIDTH`, `[31:16]` `MAX_IMAGE_HEIGHT` |
| `0x10` | WIDTH | RW | `[15:0]` image width (clamped on write) |
| `0x14` | HEIGHT | RW | `[15:0]` image height (clamped on write) |
| `0x18` | CTRL | WO | `[0]` APPLY — self-clearing, pulses the core reset |
| `0x1C` | STATUS | RO | `[0]` BUSY (reset pulse active), `[1]` pixel-stream `TREADY` mirror |

Reconfigure by writing WIDTH/HEIGHT and setting CTRL.APPLY: the wrapper resets the core itself and latches the new dimensions, so no separate reset is needed. **APPLY aborts any image in flight — only apply between images**, not during an acquisition. Same-size images need no APPLY. The map ships as a C header, [`Sources/Xilinx/ojls_regs.h`](Sources/Xilinx/ojls_regs.h).

---

## Performance & Resources

Xilinx Zynq UltraScale+ `xczu7eg-fbvb900-1-e` (speed grade −1), Vivado 2025.2. True fmax (over-constrained until timing fails), RTL-only — no floorplanning or vendor primitives. Representative, not guaranteed.

Each configuration is implemented with four Vivado strategies. fmax tables in MHz, best per row in bold; resources from the Default strategy. Reproduce with [`Scripts/run_fmax_sweep.sh`](Scripts/run_fmax_sweep.sh).

### Maximum frequency vs `MAX_IMAGE_WIDTH`

<img src="Docs/Images/fmax_vs_size.png" alt="Maximum frequency vs MAX_IMAGE_WIDTH" width="600"><br>
<sub>Constant: <code>BITNESS</code> = 12 bits</sub>

| `MAX_IMAGE_WIDTH` | Default | ExplorePostRoutePhysOpt | NetDelay_high | Congestion_SpreadLogic_high |
|------------------:|--------:|------------------------:|--------------:|----------------------------:|
| 4096 | 390.0 | 411.9 | 402.4 | **423.9** |
| 8192 | 402.4 | 424.8 | 425.5 | **432.0** |
| 12288 | 398.2 | 411.5 | **436.3** | 422.8 |
| 16384 | 427.0 | **429.4** | 421.9 | 417.7 |
| 32768 | 377.5 | 401.1 | **430.5** | 389.6 |
| 65535 | 365.1 | 356.2 | **395.7** | 351.6 |

### Resource usage vs `MAX_IMAGE_WIDTH`

<img src="Docs/Images/util_vs_size.png" alt="Resource usage vs MAX_IMAGE_WIDTH" width="600"><br>
<sub>Constant: <code>BITNESS</code> = 12 bits</sub>

| `MAX_IMAGE_WIDTH` | LUTs | FFs | BRAM tiles |
|------------------:|-----:|----:|-----------:|
| 4096 | 6649 | 2478 | 2.5 |
| 8192 | 6672 | 2538 | 4.0 |
| 12288 | 6717 | 2529 | 5.5 |
| 16384 | 6697 | 2547 | 6.5 |
| 32768 | 6701 | 2606 | 13.0 |
| 65535 | 6739 | 2549 | 25.0 |

### Maximum frequency vs `BITNESS`

<img src="Docs/Images/fmax_vs_bitness.png" alt="Maximum frequency vs BITNESS" width="600"><br>
<sub>Constant: <code>MAX_IMAGE_WIDTH</code> = 12288</sub>

| `BITNESS` | Default | ExplorePostRoutePhysOpt | NetDelay_high | Congestion_SpreadLogic_high |
|----------:|--------:|------------------------:|--------------:|----------------------------:|
| 8 | 435.7 | 429.0 | **465.1** | 439.8 |
| 10 | 403.2 | 434.8 | 436.5 | **439.4** |
| 12 | 398.2 | 411.5 | **436.3** | 422.8 |
| 14 | 346.9 | 406.2 | **415.8** | 397.9 |
| 16 | 395.9 | 370.4 | 404.7 | **410.2** |

### Resource usage vs `BITNESS`

<img src="Docs/Images/util_vs_bitness.png" alt="Resource usage vs BITNESS" width="600"><br>
<sub>Constant: <code>MAX_IMAGE_WIDTH</code> = 12288</sub>

| `BITNESS` | LUTs | FFs | BRAM tiles |
|----------:|-----:|----:|-----------:|
| 8 | 5655 | 2236 | 3.5 |
| 10 | 6134 | 2347 | 4.0 |
| 12 | 6717 | 2529 | 5.5 |
| 14 | 7392 | 2683 | 6.5 |
| 16 | 8259 | 2853 | 7.5 |

---

## Verification

OpenJLS is verified in [NVC](https://www.nickg.me.uk/nvc/) at RTL and gate level, with formal proofs, and on hardware. Results are published in the **[verification report](https://isentropic-fpga.github.io/OpenJLS/)**.

| Suite | Status | Test/Cov | Summary |
|---|---|---|---|
| NVC code coverage | info | 99.7% | Statement coverage<sup>1</sup> |
| OSVVM suite | PASS | 100% | 281 tests<sup>2</sup> |
| Formal | PASS | 100% | 400/400 checks<sup>3</sup> |
| Golden model | PASS | 100% | 11575/11575 images<sup>4</sup> |
| Post-synth OSVVM | PASS | 100% | Control-plane stress<sup>5</sup> |
| Post-synth golden model | PASS | 100% | 169/169 images<sup>6</sup> |
| Netlist equivalence | PASS | 100% | 740/740 parts<sup>7</sup> |
| Mutation | PASS | 100% | 2351/2351 mutants<sup>8</sup> |
| HIL golden model | PASS | 100% | 11659/11659 images<sup>9</sup> |

<sub>
<sup>1</sup> Per-file breakdown and the review of each uncovered line are in the verification report.<br>
<sup>2</sup> 37,921,183 affirmations (module + top + AXI wrappers).<br>
<sup>3</sup> 343 full proofs, 57 fault-injection checks that fail as required.<br>
<sup>4</sup> Byte-exact vs CharLS: 5575 from reset, 6000 same-size images streamed with no reset between them, and 1500 random streams.<br>
<sup>5</sup> 155,471 affirmations on the gate-level netlist.<br>
<sup>6</sup> 8-bit images up to 0.05 MP, byte-exact vs CharLS.<br>
<sup>7</sup> Proof that the Vivado synthesis netlist matches the RTL cycle by cycle, at <code>BITNESS</code> 8 and 4096×4096; RAM contents and implementation steps after synthesis are not covered.<br>
<sup>8</sup> Single-line RTL changes: 2140 caught by the suites, 211 shown not to change an output.<br>
<sup>9</sup> Byte-exact vs CharLS on an XCKU3P PCIe card at 325 MHz: 5659 from reset, 6000 same-size images streamed with no reset between them.
</sub>

- **OSVVM** — 32 module testbenches against independent T.87 reference models, a top-level control-plane stress test, and AXI wrapper tests, all with requirements tracking.
- **Coverage** — OSVVM functional coverage plus NVC statement coverage.
- **Golden model** — byte-exact against [CharLS](https://github.com/team-charls/charls) and the official ISO/IEC 14495-1 reference vectors, both per image from reset and on same-size images streamed with no reset between them. Each RTL version also runs 1500 streams of random size, depth, output width, valid and ready.
- **Design contracts** — PSL assertions on the handshakes, checked every run.
- **Formal** — proofs over all input sequences with SymbiYosys: top-level control invariants, the RTL assertions and module contracts, the per-sample T.87 modules against a transcription of the T.87 C code, bit and byte stream order, context forwarding, framer margin and datapath ranges. Each property also runs with an injected fault that it must catch. Scope and limits: [`Verification/Formal`](Verification/Formal/README.md).
- **Post-synthesis** — stress test and a golden subset re-run on the gate-level netlist.
- **Netlist equivalence** — [EQY](https://github.com/YosysHQ/eqy) proof over every input sequence that the synthesis netlist computes the same outputs as the RTL. Scope and limits: [`Verification/Equivalence`](Verification/Equivalence/README.md).
- **Mutation** — each mutant changes one line of the RTL; the other suites must catch it, or the change must be shown not to affect an output. Method: [`Verification/Mutation`](Verification/Mutation/README.md).
- **Hardware-in-the-loop** — full corpus and the no-reset streams encoded on an XCKU3P PCIe card at depths 8–16, zero mismatches; reproducible via the [EncodeOverPCIe demo](https://github.com/isentropic-fpga/OpenJLS-Demos/tree/main/EncodeOverPCIe).

**Golden-model dataset** — 5659 images: 5575 from 4×1 up to 0.5 MP, run in simulation and on hardware, plus 84 full-size originals run on hardware only:

| Source | Set | Images |
|---|---|--:|
| [USC-SIPI](https://sipi.usc.edu/database/) | Aerials, textures, miscellaneous, sequences | 318 |
| [imagecompression.info](http://imagecompression.info/test_images/) | 8-bit and 16-bit natural photographs | 90 |
| Generated stress probes | Boundary, predictor-adversarial, context-limit, long-run, high-entropy and fuzz patterns | 65 |
| Natural derived | Random crops of the 16-bit photographs, rescaled to each depth 9–16 (~300 per depth) | 2402 |
| Generated noise probes | White and 1/f^β (smoothed) noise, random sizes and value ranges, 300 per depth 8–16 | 2700 |
| Full-size originals | Unsliced USC-SIPI and imagecompression.info images over 0.5 MP, hardware only | 84 |

| Bits | Natural | Natural derived | Noise probes | Stress probes | Full-size originals | Total |
|--:|--:|--:|--:|--:|--:|--:|
| 8 | 363 | 0 | 300 | 3 | 69 | 735 |
| 9 | 0 | 300 | 300 | 4 | 0 | 604 |
| 10 | 0 | 301 | 300 | 4 | 0 | 605 |
| 11 | 0 | 300 | 300 | 4 | 0 | 604 |
| 12 | 0 | 300 | 300 | 4 | 0 | 604 |
| 13 | 0 | 300 | 300 | 4 | 0 | 604 |
| 14 | 0 | 301 | 300 | 4 | 0 | 605 |
| 15 | 0 | 300 | 300 | 4 | 0 | 604 |
| 16 | 45 | 300 | 300 | 34 | 15 | 694 |
| **All** | **408** | **2402** | **2700** | **65** | **84** | **5659** |

The public datasets are natural only at 8 and 16 bits. The natural-derived images ([`gen_depth_tiles.py`](Verification/Golden%20model/imageprep/gen_depth_tiles.py)) rescale random 4×1 to 640×384 crops of the 16-bit photographs to each depth 9–16, giving every depth real texture. The noise probes ([`gen_noise_probes.py`](Verification/Golden%20model/imageprep/gen_noise_probes.py)) span incompressible white noise to smooth, run-mode-heavy 1/f^β gradients. The stress probes ([`gen_stress.py`](Verification/Golden%20model/imageprep/gen_stress.py)) cover boundary geometries (4×1 up to 65535×1), MED-adversarial patterns, context limits at each depth, 65535-pixel runs and a tiny-image fuzz batch. All generators are seeded. Images over 0.5 MP are sliced into three full-width strips of up to 64 rows ([`slice_large.py`](Verification/Golden%20model/imageprep/slice_large.py)); their originals run on hardware only.

---

## Demos

End-to-end example projects live in a companion repository, [**OpenJLS-Demos**](https://github.com/isentropic-fpga/OpenJLS-Demos), each pinning the core as a submodule at its verified commit.

- **[EncodeOverEthernet](https://github.com/isentropic-fpga/OpenJLS-Demos/tree/main/EncodeOverEthernet)** — streams raw images to a PYNQ-Z2 over Ethernet, encodes them 100% in the FPGA, and streams the `.jls` files back.
- **[EncodeOverPCIe](https://github.com/isentropic-fpga/OpenJLS-Demos/tree/main/EncodeOverPCIe)** — streams raw images from a host PC to an XCKU3P PCIe card and reads the `.jls` files back.

---

## Licensing

OpenJLS is dual-licensed:

- **[GPL v3](LICENSE.md)** — free under GPL v3 terms: distributing a product that contains OpenJLS requires releasing the design under GPL v3.
- **Commercial License** — for use in proprietary/closed-source products without GPL obligations. Contact [Isentropic](https://isentropic.com.br/contact) at contact@isentropic.com.br for pricing and terms.

**Evaluation is unrestricted.** You can clone, simulate, synthesize, and test OpenJLS freely under the GPL. A commercial license is only required when shipping a product.

**Names and logos are not covered by the GPL.** The OpenJLS and Isentropic wordmarks and logos in `Docs/Images/` may be redistributed as part of an unmodified OpenJLS, but the license grant on the code does not extend to them. Forks and derivative works should carry their own name and marks.

---

## Dependencies

**Using the IP** needs only open-logic, committed in-tree. **Running the verification suite** needs the Linux toolchain under Verification below; none of it is part of, or distributed with, the IP.

### Base IP

| Component | License | Notes |
|---|---|---|
| [open-logic](https://github.com/open-logic/open-logic) | LGPL-2.1+ with PSI HDL exception | Vendor-agnostic memory and FIFO primitives, written in VHDL-2008. Weak copyleft confined to its own files; the exception explicitly permits distributing FPGA bitstreams under your own terms. |

### Verification

The verification flows are bash-driven and built around the NVC simulator; they run on Linux and are not supported on Windows.
None of the components below are committed to the repository — running [`ThirdParty/fetch_third_party.sh`](ThirdParty/fetch_third_party.sh) materializes them all: vendoring the HDL with its license texts, building CharLS from source, and installing NVC.

| Component | License | Notes |
|---|---|---|
| [NVC](https://www.nickg.me.uk/nvc/) | GPL-3.0 | VHDL simulator for all simulation, coverage, and post-synthesis flows; developed and tested with NVC 1.23. Not vendored — its GPL covers the simulator, not the IP it runs. |
| [CharLS](https://github.com/team-charls/charls) | BSD-3-Clause | JPEG-LS reference encoder for the golden-model cross-check; built from source at a pinned commit by `ThirdParty/fetch_third_party.sh`. |
| [OSVVM](https://github.com/OSVVM/OSVVM) | Apache-2.0 | VHDL verification library used by the testbench suite. |
| [OSVVM-Scripts](https://github.com/OSVVM/OSVVM-Scripts) | Apache-2.0 | Regression and report-generation script flow. |
| [tcllib](https://github.com/tcltk/tcllib) | Tcl/BSD-style | `fileutil` and `yaml` modules required by the report scripts. |

Two flows need tools that `fetch_third_party.sh` does not install:

| Component | License | Notes |
|---|---|---|
| [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build) | ISC and others | GHDL, Yosys and SymbiYosys for the formal flow; pinned to the 2026-10-13 build, as later builds break the GHDL plugin. Path set by `OSS_CAD_SUITE`. |
| AMD Vivado | Proprietary | Synthesis of the gate-level netlist for the post-synthesis flows only. |

NVC installs through your OS package manager — the script handles Ubuntu and Arch automatically; elsewhere install it manually from the [NVC docs](https://www.nickg.me.uk/nvc/). No dependency imposes copyleft on the OpenJLS sources, so the dual-licensing model above is unaffected. Redistribution must retain the third-party notices and license texts in `ThirdParty/`.

---

## References

- [Key Architectural Optimizations for Hardware Efficient JPEG-LS Encoder](https://www.researchgate.net/publication/331795298_Key_Architectural_Optimizations_for_Hardware_Efficient_JPEG-LS_Encoder) — Y. M. Mert, IEEE (2018). The hardware architecture OpenJLS is based on.
- [ISO/IEC 14495-1](https://www.itu.int/rec/T-REC-T.87) — JPEG-LS standard specification (ITU-T T.87)
- [open-logic](https://github.com/open-logic/open-logic) — Vendor-agnostic VHDL building blocks used in this project
- [OSVVM](https://osvvm.org/) — VHDL verification methodology (constrained-random + functional coverage) used by the testbench suite
- [NVC](https://www.nickg.me.uk/nvc/) — VHDL simulator used for all simulation, coverage, and post-synthesis flows
- [CharLS](https://github.com/team-charls/charls) — JPEG-LS reference codec used as the golden model for conformance

---

## Contact

OpenJLS is developed and maintained by

<a href="https://isentropic.com.br">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/Images/isentropic-wordmark-dark.svg">
    <img alt="Isentropic" src="Docs/Images/isentropic-wordmark.svg" width="200">
  </picture>
</a>

For commercial licensing, technical questions, or collaboration inquiries: [isentropic.com.br](https://isentropic.com.br/contact) or contact@isentropic.com.br
