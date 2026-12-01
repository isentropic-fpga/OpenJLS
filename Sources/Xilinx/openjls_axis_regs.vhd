-- Copyright (C) 2026 Vitor Mendes Camilo
-- SPDX-License-Identifier: GPL-3.0-only
--
-- This file is part of OpenJLS. Available under GPLv3 or a
-- commercial license. See LICENSE and README for details.
--
-- openjls_axis_regs: AXI4-Lite registers and reset controller around openjls_axis
--
-- Write WIDTH/HEIGHT, then CTRL.APPLY: a one-cycle core reset samples them; AXI-Lite stays on
-- aresetn. Unchanged dimensions need no APPLY. During the pulse BUSY = 1, TREADY is low and
-- a register write waits for the pulse to end. WIDTH/HEIGHT clamp on write, so readback is the value in use.
--
--   0x00  ID       RO  "OJLS" (0x4F4A4C53)
--   0x04  VERSION  RO  0x00MMmmpp
--   0x08  CAPS     RO  [7:0] BITNESS, [15:8] OUT_WIDTH / 8
--   0x0C  MAXDIM   RO  [15:0] MAX_IMAGE_WIDTH, [31:16] MAX_IMAGE_HEIGHT
--   0x10  WIDTH    RW  [15:0] image width
--   0x14  HEIGHT   RW  [15:0] image height
--   0x18  CTRL     WO  [0] APPLY, self-clearing
--   0x1C  STATUS   RO  [0] BUSY, [1] s_axis_pixel TREADY

library ieee;
  use ieee.std_logic_1164.all;
  use ieee.numeric_std.all;
  use work.openjls_pkg.all;

-- <prefix>_* port names: Vivado IP integrator infers the interfaces from them
-- vsg_off port_010 port_map_002

entity openjls_axis_regs is
  generic (
    BITNESS             : positive range 8 to 16    := 12;
    MAX_IMAGE_WIDTH     : positive range 4 to 65535 := 4096;
    MAX_IMAGE_HEIGHT    : positive range 1 to 65535 := 4096;
    OUT_WIDTH           : positive range 48 to 1024 := CO_OUT_WIDTH_STD
  );
  port (
    aclk                : in    std_logic;
    aresetn             : in    std_logic;
    -- AXI4-Lite config and status
    s_axi_ctrl_awaddr   : in    std_logic_vector(7 downto 0);
    s_axi_ctrl_awprot   : in    std_logic_vector(2 downto 0);
    s_axi_ctrl_awvalid  : in    std_logic;
    s_axi_ctrl_awready  : out   std_logic;
    s_axi_ctrl_wdata    : in    std_logic_vector(31 downto 0);
    s_axi_ctrl_wstrb    : in    std_logic_vector(3 downto 0);
    s_axi_ctrl_wvalid   : in    std_logic;
    s_axi_ctrl_wready   : out   std_logic;
    s_axi_ctrl_bresp    : out   std_logic_vector(1 downto 0);
    s_axi_ctrl_bvalid   : out   std_logic;
    s_axi_ctrl_bready   : in    std_logic;
    s_axi_ctrl_araddr   : in    std_logic_vector(7 downto 0);
    s_axi_ctrl_arprot   : in    std_logic_vector(2 downto 0);
    s_axi_ctrl_arvalid  : in    std_logic;
    s_axi_ctrl_arready  : out   std_logic;
    s_axi_ctrl_rdata    : out   std_logic_vector(31 downto 0);
    s_axi_ctrl_rresp    : out   std_logic_vector(1 downto 0);
    s_axi_ctrl_rvalid   : out   std_logic;
    s_axi_ctrl_rready   : in    std_logic;
    -- Pixel in, right-justified
    s_axis_pixel_tdata  : in    std_logic_vector(8 * ((BITNESS + 7) / 8) - 1 downto 0);
    s_axis_pixel_tvalid : in    std_logic;
    s_axis_pixel_tlast  : in    std_logic;
    s_axis_pixel_tready : out   std_logic;
    -- Encoded .jls out
    m_axis_jls_tdata    : out   std_logic_vector(OUT_WIDTH - 1 downto 0);
    m_axis_jls_tkeep    : out   std_logic_vector(OUT_WIDTH / 8 - 1 downto 0);
    m_axis_jls_tvalid   : out   std_logic;
    m_axis_jls_tlast    : out   std_logic;
    m_axis_jls_tready   : in    std_logic
  );

  -- Vivado IP integrator interface inference
  attribute x_interface_info                   : string;
  attribute x_interface_parameter              : string;
  attribute x_interface_info of aclk           : signal is "xilinx.com:signal:clock:1.0 aclk CLK";
  -- Vivado associates aresetn with aclk by name
  attribute x_interface_parameter of aclk      : signal is "ASSOCIATED_BUSIF s_axi_ctrl:s_axis_pixel:m_axis_jls";
  attribute x_interface_info of aresetn        : signal is "xilinx.com:signal:reset:1.0 aresetn RST";
  attribute x_interface_parameter of aresetn   : signal is "POLARITY ACTIVE_LOW";
end entity openjls_axis_regs;

architecture rtl of openjls_axis_regs is

  constant VERSION     : std_logic_vector(31 downto 0) := x"00010600";

  -- Word addresses (byte offset / 4)
  constant REG_ID      : natural := 0;
  constant REG_VERSION : natural := 1;
  constant REG_CAPS    : natural := 2;
  constant REG_MAXDIM  : natural := 3;
  constant REG_WIDTH   : natural := 4;
  constant REG_HEIGHT  : natural := 5;
  constant REG_CTRL    : natural := 6;
  constant REG_STATUS  : natural := 7;

  -- Configuration registers
  signal sWidth        : unsigned(15 downto 0);
  signal sHeight       : unsigned(15 downto 0);

  -- Reset controller
  signal sSoftRst      : std_logic;
  signal sCoreRst      : std_logic;

  -- AXI-Lite, one outstanding transaction per channel
  signal sWrReady      : std_logic;
  signal sWrHandshake  : std_logic;
  signal sRdReady      : std_logic;
  signal sRdHandshake  : std_logic;
  signal sBValid       : std_logic;
  signal sRValid       : std_logic;
  signal sRData        : std_logic_vector(31 downto 0);

  signal sReadyMirror  : std_logic;

  -- WSTRB merge into the low 16 bits, then the core's clamp, so readback shows the value in use

  function merge_clamp_dim (
    vcur   : unsigned(15 downto 0);
    vwdata : std_logic_vector(31 downto 0);
    vwstrb : std_logic_vector(3 downto 0);
    vmindim : natural;
    vmaxdim : natural
  ) return unsigned is

    variable vNew : unsigned(15 downto 0);

  begin

    vNew := vcur;

    if (vwstrb(0) = '1') then
      vNew(7 downto 0) := unsigned(vwdata(7 downto 0));
    end if;

    if (vwstrb(1) = '1') then
      vNew(15 downto 8) := unsigned(vwdata(15 downto 8));
    end if;

    if (vNew < vmindim or vNew > vmaxdim) then
      vNew := to_unsigned(vmaxdim, vNew'length);
    end if;

    return vNew;

  end function merge_clamp_dim;

begin

  -- AXI4-Lite write ---
  -- AW and W are accepted together: ready may depend on valid, not the reverse.
  -- Ready stays low in reset and in the reset pulse, so no write is taken and lost
  sWrReady <= aresetn and not sSoftRst and not sBValid and s_axi_ctrl_awvalid and s_axi_ctrl_wvalid;

  sWrHandshake <= s_axi_ctrl_awvalid and s_axi_ctrl_wvalid and sWrReady;

  s_axi_ctrl_awready <= sWrReady;
  s_axi_ctrl_wready  <= sWrReady;
  s_axi_ctrl_bresp   <= "00"; -- OKAY; RO/unmapped writes have no effect
  s_axi_ctrl_bvalid  <= sBValid;

  p_axi_write : process (aclk) is

    variable vAddrWord : natural;

  begin

    if rising_edge(aclk) then
      if (aresetn = '0') then
        sBValid  <= '0';
        sWidth   <= to_unsigned(MAX_IMAGE_WIDTH, sWidth'length);
        sHeight  <= to_unsigned(MAX_IMAGE_HEIGHT, sHeight'length);
        sSoftRst <= '0';
      else
        -- One-cycle pulse resets the whole core; an APPLY write below overrides this
        sSoftRst <= '0';

        if (sBValid = '1' and s_axi_ctrl_bready = '1') then
          sBValid <= '0';
        end if;

        if (sWrHandshake = '1') then
          sBValid   <= '1';
          vAddrWord := to_integer(unsigned(s_axi_ctrl_awaddr(7 downto 2)));

          case vAddrWord is

            when REG_WIDTH =>

              sWidth <= merge_clamp_dim(sWidth, s_axi_ctrl_wdata, s_axi_ctrl_wstrb, CO_MIN_IMAGE_WIDTH, MAX_IMAGE_WIDTH);

            when REG_HEIGHT =>

              sHeight <= merge_clamp_dim(sHeight, s_axi_ctrl_wdata, s_axi_ctrl_wstrb, CO_MIN_IMAGE_HEIGHT, MAX_IMAGE_HEIGHT);

            when REG_CTRL =>

              if (s_axi_ctrl_wstrb(0) = '1' and s_axi_ctrl_wdata(0) = '1') then
                sSoftRst <= '1';
              end if;

            when others =>

              null;

          end case;

        end if;
      end if;
    end if;

  end process p_axi_write;

  -- AXI4-Lite read ---

  sRdReady <= aresetn and not sRValid and s_axi_ctrl_arvalid;

  sRdHandshake <= s_axi_ctrl_arvalid and sRdReady;

  s_axi_ctrl_arready <= sRdReady;
  s_axi_ctrl_rresp   <= "00"; -- OKAY; unmapped reads return zero
  s_axi_ctrl_rvalid  <= sRValid;
  s_axi_ctrl_rdata   <= sRData;

  p_axi_read : process (aclk) is

    variable vAddrWord : natural;

  begin

    if rising_edge(aclk) then
      if (aresetn = '0') then
        sRValid <= '0';
        sRData  <= (others => '0');
      else
        if (sRValid = '1' and s_axi_ctrl_rready = '1') then
          sRValid <= '0';
        elsif (sRdHandshake = '1') then
          sRValid   <= '1';
          vAddrWord := to_integer(unsigned(s_axi_ctrl_araddr(7 downto 2)));
          sRData    <= (others => '0');

          case vAddrWord is

            when REG_ID =>

              sRData <= x"4F4A4C53";                                                       -- "OJLS"

            when REG_VERSION =>

              sRData <= VERSION;

            when REG_CAPS =>

              sRData(7 downto 0)  <= std_logic_vector(to_unsigned(BITNESS, 8));
              sRData(15 downto 8) <= std_logic_vector(to_unsigned(OUT_WIDTH / 8, 8));

            when REG_MAXDIM =>

              sRData(15 downto 0)  <= std_logic_vector(to_unsigned(MAX_IMAGE_WIDTH, 16));
              sRData(31 downto 16) <= std_logic_vector(to_unsigned(MAX_IMAGE_HEIGHT, 16));

            when REG_WIDTH =>

              sRData(15 downto 0) <= std_logic_vector(sWidth);

            when REG_HEIGHT =>

              sRData(15 downto 0) <= std_logic_vector(sHeight);

            when REG_STATUS =>

              sRData(0) <= sSoftRst;
              sRData(1) <= sReadyMirror;

            when others =>

              null;

          end case;

        end if;
      end if;
    end if;

  end process p_axi_read;

  -- Reset controller and core ---
  sCoreRst <= (not aresetn) or sSoftRst;

  s_axis_pixel_tready <= sReadyMirror;

  u_openjls_axis : entity work.openjls_axis(rtl)
    generic map (
      BITNESS             => BITNESS,
      MAX_IMAGE_WIDTH     => MAX_IMAGE_WIDTH,
      MAX_IMAGE_HEIGHT    => MAX_IMAGE_HEIGHT,
      OUT_WIDTH           => OUT_WIDTH
    )
    port map (
      iClk                => aclk,
      iRst                => sCoreRst,
      iImageWidth         => std_logic_vector(sWidth),
      iImageHeight        => std_logic_vector(sHeight),
      s_axis_pixel_tdata  => s_axis_pixel_tdata,
      s_axis_pixel_tvalid => s_axis_pixel_tvalid,
      s_axis_pixel_tlast  => s_axis_pixel_tlast,
      s_axis_pixel_tready => sReadyMirror,
      m_axis_jls_tdata    => m_axis_jls_tdata,
      m_axis_jls_tkeep    => m_axis_jls_tkeep,
      m_axis_jls_tvalid   => m_axis_jls_tvalid,
      m_axis_jls_tlast    => m_axis_jls_tlast,
      m_axis_jls_tready   => m_axis_jls_tready
    );

end architecture rtl;
