# Copyright (C) 2026 Vitor Mendes Camilo
# SPDX-License-Identifier: GPL-3.0-only
# Keep the OLO RAMs as separate cells: the equivalence check cuts them out as black boxes
set_property KEEP_HIERARCHY TRUE [get_cells {u_ctx_ram/olo_base_ram_sdp_inst u_line_buffer/fifo_inst/i_ram u_byte_stuffer/fifo_inst/i_ram u_byte_stuffer/byte_valid_fifo_inst/i_ram}]
