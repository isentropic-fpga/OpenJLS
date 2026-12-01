-- Copyright (C) 2026 Vitor Mendes Camilo
-- SPDX-License-Identifier: GPL-3.0-only
--
-- This file is part of OpenJLS. Available under GPLv3 or a
-- commercial license. See LICENSE and README for details.
--
-- tb_openjls_axis_regs_osvvm: openjls_axis_regs register map and APPLY against the H.3 golden
--
-- Guidelines:
--   G2.Range    N/A: register file, clamps only (no asserts)
--   G2.Clamp    N/A: no accumulator
--   G3.Stim     N/A: register values
--   G4 other    N/A: Edge/Run/Coding/Stream not in scope

library ieee;
  use ieee.std_logic_1164.all;
  use ieee.numeric_std.all;
  use work.openjls_pkg.all;

library osvvm;
  context osvvm.OsvvmContext;
  use osvvm.ScoreboardPkg_slv.all;

library osvvm_axi4;
  context osvvm_axi4.AxiStreamContext;
  context osvvm_axi4.Axi4LiteContext;

library tb_support;
  use tb_support.tb_support_pkg.all;

entity tb_openjls_axis_regs_osvvm is
  generic (
    MAX_W     : positive range 4 to 65535 := 4096;
    MAX_H     : positive range 1 to 65535 := 4096;
    OUT_WIDTH : positive range 48 to 1024 := CO_OUT_WIDTH_STD
  );
end entity tb_openjls_axis_regs_osvvm;

architecture sim of tb_openjls_axis_regs_osvvm is

  constant CLK_PERIOD : time := CLK_PERIOD_DEFAULT;

  -- AXI4-Lite control bus
  constant ADDR_W : natural := 32;
  constant DATA_W : natural := 32;

  -- Register offsets, as in openjls_axis_regs.vhd
  constant A_ID      : std_logic_vector(ADDR_W - 1 downto 0) := x"00000000";
  constant A_VERSION : std_logic_vector(ADDR_W - 1 downto 0) := x"00000004";
  constant A_CAPS    : std_logic_vector(ADDR_W - 1 downto 0) := x"00000008";
  constant A_MAXDIM  : std_logic_vector(ADDR_W - 1 downto 0) := x"0000000C";
  constant A_WIDTH   : std_logic_vector(ADDR_W - 1 downto 0) := x"00000010";
  constant A_HEIGHT  : std_logic_vector(ADDR_W - 1 downto 0) := x"00000014";
  constant A_CTRL    : std_logic_vector(ADDR_W - 1 downto 0) := x"00000018";
  constant A_STATUS  : std_logic_vector(ADDR_W - 1 downto 0) := x"0000001C";
  constant A_UNMAP   : std_logic_vector(ADDR_W - 1 downto 0) := x"00000020";

  constant EXP_ID      : std_logic_vector(31 downto 0) := x"4F4A4C53";           -- "OJLS"
  constant EXP_VERSION : std_logic_vector(31 downto 0) := x"00010600";           -- 1.6.0
  constant EXP_CAPS    : std_logic_vector(31 downto 0) :=
    std_logic_vector(to_unsigned(H3_BITNESS + (OUT_WIDTH / 8) * 256, 32));
  constant EXP_MAXDIM  : std_logic_vector(31 downto 0) :=
    std_logic_vector(to_unsigned(MAX_W + MAX_H * 65536, 32));
  constant MAX_W_SLV   : std_logic_vector(15 downto 0) := std_logic_vector(to_unsigned(MAX_W, 16));
  constant MAX_H_SLV   : std_logic_vector(15 downto 0) := std_logic_vector(to_unsigned(MAX_H, 16));

  -- Stream side
  constant PIX_DATA_W : natural := 8;
  constant JLS_DATA_W : natural := OUT_WIDTH;
  constant ID_W   : natural := 8;
  constant DEST_W : natural := 4;
  constant USER_W : natural := 4;
  constant PARAM_W : natural := ID_W + DEST_W + USER_W + 1;

  constant CINIT_ID   : std_logic_vector(ID_W - 1 downto 0)   := (others => '0');
  constant CINIT_DEST : std_logic_vector(DEST_W - 1 downto 0) := (others => '0');
  constant CINIT_USER : std_logic_vector(USER_W - 1 downto 0) := (others => '0');

  signal clk    : std_logic := '0';
  signal nReset : std_logic := '0';
  -- A second reset on the DUT only, with requests held valid through it
  signal sTbRst       : std_logic := '0';
  signal sDutRstN     : std_logic;
  signal sRstAwValid  : natural := 0;
  signal sRstArValid  : natural := 0;
  signal sApplyObserved : std_logic := '0';
  signal sStreamReset : std_logic;
  -- Drives WDATA(0) high under a write with WSTRB(0) clear, which the Manager VC cannot do
  signal sForceData0  : std_logic := '0';
  signal sWData       : std_logic_vector(DATA_W - 1 downto 0);
  signal sAlignAr     : std_logic := '0';
  signal sAwCount     : natural := 0;
  signal sBCount      : natural := 0;
  signal sArValid     : std_logic;

  -- AXI4-Lite manager <-> DUT control bus
  signal AxiBus : Axi4LiteRecType(
    WriteAddress(Addr(ADDR_W - 1 downto 0)),
    WriteData(Data(DATA_W - 1 downto 0), Strb(DATA_W / 8 - 1 downto 0)),
    ReadAddress(Addr(ADDR_W - 1 downto 0)),
    ReadData(Data(DATA_W - 1 downto 0))
  );

  signal ManagerRec : AddressBusRecType(
    Address(ADDR_W - 1 downto 0),
    DataToModel(DATA_W - 1 downto 0),
    DataFromModel(DATA_W - 1 downto 0)
  );

  -- Pixel AXI4-Stream (TB transmitter -> DUT slave)
  signal sPixTValid : std_logic;
  signal sPixTReady : std_logic;
  signal sPixTData  : std_logic_vector(PIX_DATA_W - 1 downto 0);
  signal sPixTLast  : std_logic;
  signal sPixTID    : std_logic_vector(ID_W - 1 downto 0);
  signal sPixTDest  : std_logic_vector(DEST_W - 1 downto 0);
  signal sPixTUser  : std_logic_vector(USER_W - 1 downto 0);
  signal sPixTStrb  : std_logic_vector(PIX_DATA_W / 8 - 1 downto 0);
  signal sPixTKeep  : std_logic_vector(PIX_DATA_W / 8 - 1 downto 0);

  -- Encoded AXI4-Stream (DUT master -> TB receiver)
  signal sJlsTValid : std_logic;
  signal sJlsTReady : std_logic;
  signal sJlsTData  : std_logic_vector(JLS_DATA_W - 1 downto 0);
  signal sJlsTKeep  : std_logic_vector(JLS_DATA_W / 8 - 1 downto 0);
  signal sJlsTLast  : std_logic;
  signal sJlsTID    : std_logic_vector(ID_W - 1 downto 0)   := (others => '0');
  signal sJlsTDest  : std_logic_vector(DEST_W - 1 downto 0) := (others => '0');
  signal sJlsTUser  : std_logic_vector(USER_W - 1 downto 0) := (others => '0');
  signal sJlsTStrb  : std_logic_vector(JLS_DATA_W / 8 - 1 downto 0) := (others => '1');

  signal StreamTxRec : StreamRecType(
    DataToModel(PIX_DATA_W - 1 downto 0),
    DataFromModel(PIX_DATA_W - 1 downto 0),
    ParamToModel(PARAM_W - 1 downto 0),
    ParamFromModel(PARAM_W - 1 downto 0)
  );

  signal StreamRxRec : StreamRecType(
    DataToModel(JLS_DATA_W - 1 downto 0),
    DataFromModel(JLS_DATA_W - 1 downto 0),
    ParamToModel(PARAM_W - 1 downto 0),
    ParamFromModel(PARAM_W - 1 downto 0)
  );

begin

  stream_contract : monitor_stream(clk, sStreamReset, sJlsTValid, sJlsTReady, sJlsTData, sJlsTKeep, sJlsTLast, '1', false);

  -- APPLY aborts the stream; tell the monitor so a dropped pending beat is legal
  sStreamReset <= not sDutRstN or sApplyObserved;
  observe_apply : process(clk) is
  begin
    if rising_edge(clk) then
      sApplyObserved <= '0';
      if sDutRstN = '1' and AxiBus.WriteAddress.Valid = '1' and AxiBus.WriteAddress.Ready = '1'
         and AxiBus.WriteData.Valid = '1' and AxiBus.WriteData.Ready = '1'
         and AxiBus.WriteAddress.Addr(7 downto 2) = A_CTRL(7 downto 2)
         and AxiBus.WriteData.Strb(0) = '1' and AxiBus.WriteData.Data(0) = '1' then
        sApplyObserved <= '1';
      end if;
    end if;
  end process;

  -- The Manager VC does not fail a write whose response never comes
  count_writes : process(clk) is
  begin
    if rising_edge(clk) and nReset = '1' then
      if AxiBus.WriteAddress.Valid = '1' and AxiBus.WriteAddress.Ready = '1' then
        sAwCount <= sAwCount + 1;
      end if;
      if AxiBus.WriteResponse.Valid = '1' and AxiBus.WriteResponse.Ready = '1' then
        sBCount <= sBCount + 1;
      end if;
    end if;
  end process;

  sWData   <= AxiBus.WriteData.Data(DATA_W - 1 downto 1) & (AxiBus.WriteData.Data(0) or sForceData0);
  sArValid <= AxiBus.ReadAddress.Valid and (sApplyObserved or not sAlignAr);

  clk    <= not clk after CLK_PERIOD / 2;
  nReset <= '0', '1' after 8 * CLK_PERIOD;
  sDutRstN <= nReset and not sTbRst;

  -- No ready in reset: a request taken there is lost and never answered
  ready_in_reset : process(clk) is
    constant id : AlertLogIDType := GetAlertLogID("AxiLiteReadyInReset");
  begin
    if rising_edge(clk) and nReset = '1' and sDutRstN = '0' then
      AlertIf(id, AxiBus.WriteAddress.Ready = '1' or AxiBus.WriteData.Ready = '1', "AWREADY/WREADY high in reset");
      AlertIf(id, AxiBus.ReadAddress.Ready = '1', "ARREADY high in reset");
      if AxiBus.WriteAddress.Valid = '1' and AxiBus.WriteData.Valid = '1' then
        sRstAwValid <= sRstAwValid + 1;
      end if;
      if AxiBus.ReadAddress.Valid = '1' then
        sRstArValid <= sRstArValid + 1;
      end if;
    end if;
  end process;

  -- DUT and VCs ---
  u_dut : entity work.openjls_axis_regs(rtl)
    generic map (
      BITNESS          => H3_BITNESS,
      MAX_IMAGE_WIDTH  => MAX_W,
      MAX_IMAGE_HEIGHT => MAX_H,
      OUT_WIDTH        => OUT_WIDTH
    )
    port map (
      aclk    => clk,
      aresetn => sDutRstN,
      -- AXI4-Lite control
      s_axi_ctrl_awaddr  => AxiBus.WriteAddress.Addr(7 downto 0),
      s_axi_ctrl_awprot  => AxiBus.WriteAddress.Prot,
      s_axi_ctrl_awvalid => AxiBus.WriteAddress.Valid,
      s_axi_ctrl_awready => AxiBus.WriteAddress.Ready,
      s_axi_ctrl_wdata   => sWData,
      s_axi_ctrl_wstrb   => AxiBus.WriteData.Strb,
      s_axi_ctrl_wvalid  => AxiBus.WriteData.Valid,
      s_axi_ctrl_wready  => AxiBus.WriteData.Ready,
      s_axi_ctrl_bresp   => AxiBus.WriteResponse.Resp,
      s_axi_ctrl_bvalid  => AxiBus.WriteResponse.Valid,
      s_axi_ctrl_bready  => AxiBus.WriteResponse.Ready,
      s_axi_ctrl_araddr  => AxiBus.ReadAddress.Addr(7 downto 0),
      s_axi_ctrl_arprot  => AxiBus.ReadAddress.Prot,
      s_axi_ctrl_arvalid => sArValid,
      s_axi_ctrl_arready => AxiBus.ReadAddress.Ready,
      s_axi_ctrl_rdata   => AxiBus.ReadData.Data,
      s_axi_ctrl_rresp   => AxiBus.ReadData.Resp,
      s_axi_ctrl_rvalid  => AxiBus.ReadData.Valid,
      s_axi_ctrl_rready  => AxiBus.ReadData.Ready,
      -- AXI4-Stream
      s_axis_pixel_tdata  => sPixTData,
      s_axis_pixel_tvalid => sPixTValid,
      s_axis_pixel_tlast  => sPixTLast,
      s_axis_pixel_tready => sPixTReady,
      m_axis_jls_tdata    => sJlsTData,
      m_axis_jls_tkeep    => sJlsTKeep,
      m_axis_jls_tvalid   => sJlsTValid,
      m_axis_jls_tlast    => sJlsTLast,
      m_axis_jls_tready   => sJlsTReady
    );

  u_manager : Axi4LiteManager
    port map (
      Clk      => clk,
      nReset   => nReset,
      AxiBus   => AxiBus,
      TransRec => ManagerRec
    );

  u_tx : AxiStreamTransmitter
    generic map (
      MODEL_ID_NAME => "PixelInput",
      INIT_ID     => CINIT_ID,
      INIT_DEST   => CINIT_DEST,
      INIT_USER   => CINIT_USER,
      INIT_LAST   => 0,
      tperiod_Clk => CLK_PERIOD
    )
    port map (
      Clk => clk, nReset => nReset,
      TValid => sPixTValid, TReady => sPixTReady,
      TID => sPixTID, TDest => sPixTDest, TUser => sPixTUser,
      TData => sPixTData, TStrb => sPixTStrb, TKeep => sPixTKeep, TLast => sPixTLast,
      TransRec => StreamTxRec
    );

  u_rx : AxiStreamReceiver
    generic map (
      MODEL_ID_NAME => "EncodedOutput",
      INIT_ID     => CINIT_ID,
      INIT_DEST   => CINIT_DEST,
      INIT_USER   => CINIT_USER,
      INIT_LAST   => 0,
      tperiod_Clk => CLK_PERIOD
    )
    port map (
      Clk => clk, nReset => nReset,
      TValid => sJlsTValid, TReady => sJlsTReady,
      TID => sJlsTID, TDest => sJlsTDest, TUser => sJlsTUser,
      TData => sJlsTData, TStrb => sJlsTStrb, TKeep => sJlsTKeep, TLast => sJlsTLast,
      TransRec => StreamRxRec
    );

  -- Stimulus ---
  p_stim : process is

    variable rdata    : std_logic_vector(DATA_W - 1 downto 0);
    variable numBytes : integer;
    variable delayCov : DelayCoverageIDType;
    variable rxByte   : std_logic_vector(7 downto 0);
    variable reqReg   : AlertLogIDType;
    variable reqApply : AlertLogIDType;
    variable reqAbort : AlertLogIDType;
    variable vResidue : integer;
    variable ra       : CoverageIDType;
    variable rs       : CoverageIDType;

    -- APPLY a size, then confirm the core uses it: frame length through TLAST, SOF Y and X
    procedure apply_size (
      w : positive;
      h : positive
    ) is

      variable b : std_logic_vector(7 downto 0);

    begin

      Write(ManagerRec, A_WIDTH, std_logic_vector(to_unsigned(w, 32)));
      Write(ManagerRec, A_HEIGHT, std_logic_vector(to_unsigned(h, 32)));
      Write(ManagerRec, A_CTRL, x"00000001");
      WaitForClock(ManagerRec, 4);

      for i in 1 to w * h loop

        Push(StreamTxRec.BurstFifo, x"00");

      end loop;

      SendBurstAsync(StreamTxRec, w * h);
      GetBurst(StreamRxRec, numBytes);
      AffirmIf(reqReg, numBytes > 25, "APPLY " & to_string(w) & "x" & to_string(h) & " frame complete");

      for i in 0 to numBytes - 1 loop

        Pop(StreamRxRec.BurstFifo, b);

        if (i = 7) then
          AffirmIfEqual(reqReg, b, std_logic_vector(to_unsigned(h / 256, 8)), "SOF Y high");
        elsif (i = 8) then
          AffirmIfEqual(reqReg, b, std_logic_vector(to_unsigned(h mod 256, 8)), "SOF Y low");
        elsif (i = 9) then
          AffirmIfEqual(reqReg, b, std_logic_vector(to_unsigned(w / 256, 8)), "SOF X high");
        elsif (i = 10) then
          AffirmIfEqual(reqReg, b, std_logic_vector(to_unsigned(w mod 256, 8)), "SOF X low");
        end if;

      end loop;

    end procedure apply_size;

  begin

    SetTestName("tb_openjls_axis_regs_osvvm");
    SetLogEnable(PASSED, TRUE);

    wait for 0 ns;
    wait for 0 ns;
    reqReg   := GetReqID("OJLS.AxiLiteRegMap", 38);
    reqApply := GetReqID("OJLS.AxiApplyReconfig", H3_EXPECTED'length);
    reqAbort := GetReqID("OJLS.AxiAbortReencode", H3_EXPECTED'length);

    ra := NewID("G4.Branch G2.MinMax register access");
    AddBins(ra, "RO identity read", GenBin(0));
    AddBins(ra, "reset default", GenBin(1));
    AddBins(ra, "RW write/read", GenBin(2));
    AddBins(ra, "clamp over max", GenBin(3));
    AddBins(ra, "clamp under min / zero", GenBin(4));
    AddBins(ra, "partial WSTRB merge", GenBin(5));
    AddBins(ra, "skewed AW/W", GenBin(6));
    AddBins(ra, "upper lanes ignored", GenBin(7));
    AddBins(ra, "RO write dropped", GenBin(8));
    AddBins(ra, "WO/unmapped read zero", GenBin(9));
    AddBins(ra, "STATUS read", GenBin(10));

    rs := NewID("G5.States resetPhase");
    AddBins(rs, "APPLY idle", GenBin(0));
    AddBins(rs, "APPLY mid-image", GenBin(1));

    wait until nReset = '1';
    GetDelayCoverageID(StreamTxRec, delayCov);
    label_delay_coverage(delayCov, "Pixel input");
    GetDelayCoverageID(StreamRxRec, delayCov);
    label_delay_coverage(delayCov, "Encoded output");
    for channel in 1 to 5 loop
      GetDelayCoverageID(ManagerRec, delayCov, channel);
      label_delay_coverage(delayCov, "AXI-Lite channel " & to_string(channel));
    end loop;
    WaitForClock(ManagerRec, 2);

    -- Register map ---
    Read(ManagerRec, A_ID, rdata);
    AffirmIfEqual(reqReg, rdata, EXP_ID, "REG_ID");
    Read(ManagerRec, A_VERSION, rdata);
    AffirmIfEqual(reqReg, rdata, EXP_VERSION, "REG_VERSION");
    Read(ManagerRec, A_CAPS, rdata);
    AffirmIfEqual(reqReg, rdata, EXP_CAPS, "REG_CAPS");
    Read(ManagerRec, A_MAXDIM, rdata);
    AffirmIfEqual(reqReg, rdata, EXP_MAXDIM, "REG_MAXDIM");
    ICover(ra, 0);

    -- WIDTH/HEIGHT reset to the MAX generics; read before any write
    Read(ManagerRec, A_WIDTH, rdata);
    AffirmIfEqual(reqReg, rdata(15 downto 0), MAX_W_SLV, "WIDTH reset default");
    Read(ManagerRec, A_HEIGHT, rdata);
    AffirmIfEqual(reqReg, rdata(15 downto 0), MAX_H_SLV, "HEIGHT reset default");
    ICover(ra, 1);

    Write(ManagerRec, A_WIDTH, x"00000004");
    Read(ManagerRec, A_WIDTH, rdata);
    AffirmIfEqual(reqReg, rdata(15 downto 0), x"0004", "WIDTH read-write");
    Write(ManagerRec, A_HEIGHT, x"00000004");
    Read(ManagerRec, A_HEIGHT, rdata);
    AffirmIfEqual(reqReg, rdata(15 downto 0), x"0004", "HEIGHT read-write");
    ICover(ra, 2);

    -- Out-of-range writes clamp to MAX
    Write(ManagerRec, A_WIDTH, x"0000FFFF");
    Read(ManagerRec, A_WIDTH, rdata);
    AffirmIfEqual(reqReg, rdata(15 downto 0), MAX_W_SLV, "WIDTH clamp (over max)");
    ICover(ra, 3);
    Write(ManagerRec, A_WIDTH, x"00000002");
    Read(ManagerRec, A_WIDTH, rdata);
    AffirmIfEqual(reqReg, rdata(15 downto 0), MAX_W_SLV, "WIDTH clamp (under min)");
    Write(ManagerRec, A_WIDTH, x"00000003");
    Read(ManagerRec, A_WIDTH, rdata);
    AffirmIfEqual(reqReg, rdata(15 downto 0), MAX_W_SLV, "WIDTH clamp (just under min)");
    ICover(ra, 4);

    -- Partial-WSTRB byte-lane merge
    Write(ManagerRec, A_WIDTH, x"00000100");
    Write(ManagerRec, x"00000010", x"04");             -- WSTRB 0001
    Read(ManagerRec, A_WIDTH, rdata);
    AffirmIfEqual(reqReg, rdata(15 downto 0), x"0104", "WIDTH WSTRB byte0 merge");
    Write(ManagerRec, x"00000011", x"02");             -- WSTRB 0010
    Read(ManagerRec, A_WIDTH, rdata);
    AffirmIfEqual(reqReg, rdata(15 downto 0), x"0204", "WIDTH WSTRB byte1 merge");
    ICover(ra, 5);

    -- Skewed AW/W, delayed B/R ready
    SetAxi4Options(ManagerRec, WRITE_RESPONSE_READY_BEFORE_VALID, false);
    SetAxi4Options(ManagerRec, WRITE_RESPONSE_READY_DELAY_CYCLES, 5);
    SetAxi4Options(ManagerRec, READ_DATA_READY_BEFORE_VALID, false);
    SetAxi4Options(ManagerRec, READ_DATA_READY_DELAY_CYCLES, 5);
    for skew in 0 to 1 loop
      SetAxi4Options(ManagerRec, WRITE_ADDRESS_VALID_DELAY_CYCLES, 5 * skew);
      SetAxi4Options(ManagerRec, WRITE_DATA_VALID_DELAY_CYCLES, 5 * (1 - skew));
      Write(ManagerRec, A_HEIGHT, x"00000003");
      Read(ManagerRec, A_HEIGHT, rdata);
      AffirmIfEqual(reqReg, rdata, x"00000003", "skewed AW/W with delayed responses");
      ICover(ra, 6);
    end loop;
    SetAxi4Options(ManagerRec, WRITE_ADDRESS_VALID_DELAY_CYCLES, 0);
    SetAxi4Options(ManagerRec, WRITE_DATA_VALID_DELAY_CYCLES, 0);
    -- Upper byte lanes must neither change dimensions nor trigger APPLY
    Write(ManagerRec, x"00000016", x"FF");
    Write(ManagerRec, x"00000017", x"FF");
    Read(ManagerRec, A_HEIGHT, rdata);
    AffirmIfEqual(reqReg, rdata, x"00000003", "upper HEIGHT lanes ignored");
    ICover(ra, 7);
    Write(ManagerRec, A_HEIGHT, x"00000000");
    Read(ManagerRec, A_HEIGHT, rdata);
    AffirmIfEqual(reqReg, rdata(15 downto 0), MAX_H_SLV, "HEIGHT zero clamps to maximum");
    ICover(ra, 4);
    Write(ManagerRec, A_HEIGHT, x"0000FFFF");
    Read(ManagerRec, A_HEIGHT, rdata);
    AffirmIfEqual(reqReg, rdata(15 downto 0), MAX_H_SLV, "HEIGHT over maximum clamps");
    ICover(ra, 3);
    Write(ManagerRec, A_UNMAP, x"DEADBEEF");

    -- RO write is dropped with OKAY
    Write(ManagerRec, A_ID, x"DEADBEEF");
    Read(ManagerRec, A_ID, rdata);
    AffirmIfEqual(reqReg, rdata, EXP_ID, "REG_ID read-only");
    ICover(ra, 8);

    Read(ManagerRec, A_CTRL, rdata);
    AffirmIfEqual(reqReg, rdata, x"00000000", "REG_CTRL reads zero");
    Read(ManagerRec, A_UNMAP, rdata);
    AffirmIfEqual(reqReg, rdata, x"00000000", "unmapped reads zero");
    ICover(ra, 9);

    -- APPLY and encode ---
    Write(ManagerRec, A_WIDTH, x"00000004");
    Write(ManagerRec, A_HEIGHT, x"00000004");
    Write(ManagerRec, A_CTRL, x"00000001");            -- APPLY
    ICover(rs, 0);
    WaitForClock(ManagerRec, 4);
    Read(ManagerRec, A_STATUS, rdata);
    AffirmIfEqual(reqReg, rdata(0), '0', "STATUS BUSY clear after APPLY");
    AffirmIfEqual(reqReg, rdata(1), '1', "STATUS TREADY mirror high when idle");
    ICover(ra, 10);

    SetBurstMode(StreamTxRec, STREAM_BURST_BYTE_MODE);
    SetBurstMode(StreamRxRec, STREAM_BURST_BYTE_MODE);
    SetAxiStreamOptions(StreamRxRec, RECEIVE_READY_DELAY_CYCLES, 2);

    -- Writes that must not APPLY land mid-image: a soft reset would break the golden below
    PushBurst(StreamTxRec.BurstFifo, H3_PIXELS(0 to H3_PIXELS'length / 2 - 1));
    SendBurstAsync(StreamTxRec, H3_PIXELS'length / 2);
    WaitForTransaction(StreamTxRec);
    Write(ManagerRec, A_CTRL, x"FFFFFFFE");            -- bit 0 clear, WSTRB 1111
    sForceData0 <= '1';
    Write(ManagerRec, x"00000019", x"FF");             -- WSTRB 0010, WDATA(0) high
    Write(ManagerRec, x"0000001A", x"FF");             -- WSTRB 0100, WDATA(0) high
    sForceData0 <= '0';
    PushBurst(StreamTxRec.BurstFifo, H3_PIXELS(H3_PIXELS'length / 2 to H3_PIXELS'length - 1));
    SendBurstAsync(StreamTxRec, H3_PIXELS'length - H3_PIXELS'length / 2);
    GetBurst(StreamRxRec, numBytes);
    AffirmIfEqual(reqApply, numBytes, H3_EXPECTED'length, "APPLY encode byte count");
    for i in 0 to numBytes - 1 loop
      Pop(StreamRxRec.BurstFifo, rxByte);
      AffirmIfEqual(reqApply, checked_integer(unsigned(rxByte)), H3_EXPECTED(i),
                    "APPLY encode byte " & to_string(i));
    end loop;

    -- APPLY mid-image ---
    -- The aborted encode emits whole beats but no TLAST, so its residue joins the
    -- next burst; the golden must sit byte-exact at the tail
    PushBurst(StreamTxRec.BurstFifo, H3_PIXELS(0 to H3_PIXELS'length / 2 - 1));
    SendBurstAsync(StreamTxRec, H3_PIXELS'length / 2);
    WaitForTransaction(StreamTxRec);
    WaitForClock(ManagerRec, 50);                      -- drain the core pipeline
    Write(ManagerRec, A_CTRL, x"00000001");            -- APPLY
    ICover(rs, 1);
    WaitForClock(ManagerRec, 4);

    PushBurst(StreamTxRec.BurstFifo, H3_PIXELS);
    SendBurstAsync(StreamTxRec, H3_PIXELS'length);
    GetBurst(StreamRxRec, numBytes);

    vResidue := numBytes - H3_EXPECTED'length;
    AffirmIf(reqAbort,
             vResidue >= 0 and vResidue mod (OUT_WIDTH / 8) = 0,
             "aborted-image residue is whole beats (residue "
             & to_string(vResidue) & " bytes)");
    for i in 0 to numBytes - 1 loop
      Pop(StreamRxRec.BurstFifo, rxByte);
      if i >= vResidue then
        AffirmIfEqual(reqAbort, checked_integer(unsigned(rxByte)),
                      H3_EXPECTED(i - vResidue),
                      "post-abort byte " & to_string(i - vResidue));
      end if;
    end loop;

    -- Other sizes, including a width that needs both bytes of the SOF field
    apply_size(5, 1);
    apply_size(4, 2);
    apply_size(261, 2);

    -- Hold a STATUS read until the APPLY write's pulse cycle, the one cycle BUSY is high
    sAlignAr <= '1';
    ReadAddressAsync(ManagerRec, A_STATUS);
    Write(ManagerRec, A_CTRL, x"00000001");
    ReadData(ManagerRec, rdata);
    sAlignAr <= '0';
    AffirmIfEqual(reqReg, rdata(0), '1', "STATUS BUSY high in the APPLY cycle");
    WaitForClock(ManagerRec, 4);

    -- Write and reads issued in reset wait for its end, then complete. STATUS is taken in the
    -- first cycle out of reset: BUSY must be clear there
    sTbRst <= '1';
    WriteAsync(ManagerRec, A_WIDTH, x"00000005");
    ReadAddressAsync(ManagerRec, A_STATUS);
    ReadAddressAsync(ManagerRec, A_HEIGHT);
    WaitForClock(ManagerRec, 12);
    sTbRst <= '0';
    ReadData(ManagerRec, rdata);
    AffirmIfEqual(reqReg, rdata(0), '0', "read issued in reset: STATUS BUSY clear after reset");
    ReadData(ManagerRec, rdata);
    AffirmIfEqual(reqReg, rdata(15 downto 0), MAX_H_SLV, "read issued in reset: HEIGHT reset default");
    Read(ManagerRec, A_WIDTH, rdata);
    AffirmIfEqual(reqReg, rdata(15 downto 0), x"0005", "write issued in reset lands after it");
    AffirmIf(reqReg, sRstAwValid > 0 and sRstArValid > 0,
             "requests valid in reset: AW/W " & to_string(sRstAwValid) & " AR " & to_string(sRstArValid) & " cycles");
    WaitForClock(ManagerRec, 4);

    AffirmIf(reqReg, sBCount > 0 and sBCount = sAwCount, "one write response per write: " & to_string(sBCount) & " of " & to_string(sAwCount));
    affirm_covered(ra, "register access coverage closed");
    affirm_covered(rs, "reset phase coverage closed");
    WaitForClock(ManagerRec, 4);
    end_of_test("tb_openjls_axis_regs_osvvm");
    wait;

  end process p_stim;

  response_hold_monitor : process(clk) is
    variable hold_b, hold_r : boolean := false;
    variable rdata : std_logic_vector(31 downto 0);
    variable bresp, rresp : std_logic_vector(1 downto 0);
    constant id : AlertLogIDType := GetAlertLogID("AxiLiteResponseHold");
  begin
    if rising_edge(clk) then
      if nReset = '0' then
        hold_b := false;
        hold_r := false;
      else
        if hold_b then
          AffirmIf(id, AxiBus.WriteResponse.Valid = '1', "BVALID held");
          AffirmIfEqual(id, AxiBus.WriteResponse.Resp, bresp, "BRESP held");
        end if;
        if hold_r then
          AffirmIf(id, AxiBus.ReadData.Valid = '1', "RVALID held");
          AffirmIfEqual(id, AxiBus.ReadData.Data, rdata, "RDATA held");
          AffirmIfEqual(id, AxiBus.ReadData.Resp, rresp, "RRESP held");
        end if;
        hold_b := AxiBus.WriteResponse.Valid = '1' and AxiBus.WriteResponse.Ready = '0';
        hold_r := AxiBus.ReadData.Valid = '1' and AxiBus.ReadData.Ready = '0';
        bresp := AxiBus.WriteResponse.Resp;
        rresp := AxiBus.ReadData.Resp;
        rdata := AxiBus.ReadData.Data;
      end if;
    end if;
  end process;

  watchdog : process is
  begin
    wait for 20 ms;
    Alert(GetAlertLogID("Watchdog"), "AXI transaction or image completion timed out", FAILURE);
    std.env.stop;
  end process;

end architecture sim;
