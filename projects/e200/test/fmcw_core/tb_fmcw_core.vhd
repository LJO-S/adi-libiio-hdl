
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.textio.all;
--
library vunit_lib;
context vunit_lib.vunit_context;

entity fmcw_core_tb is
    generic (
        runner_cfg  : string;
        G_TB_CONFIG : string
    );
end;

architecture bench of fmcw_core_tb is
    -- --------------------
    -- Vunit config
    -- --------------------
    type t_tb_cfg is record
        ftw_start       : string;
        ftw_slope       : string;
        chirp_len       : string;
        triangle_en     : string;
        tdm_en          : string;
        capture_samples : string;
        -- commit-atomicity: second config set (B) written mid-run, and the
        -- sample offset at which to write+commit it. Unused / don't-care by
        -- every other test, but decode() reads all keys at elaboration time
        -- so run.py must still supply them on every config.
        ftw_start_b : string;
        ftw_slope_b : string;
        chirp_len_b : string;
        commit_at   : string;
        -- dechirp: DECHIRP_DLY register value, and the tb echo shift-register
        -- depth (i_adc_data = o_dac_data delayed by echo_delay samples).
        dechirp_dly : string;
        echo_delay  : string;
        -- dma-sync framing (I4 sync_src + IF_SEL hang): IF_SEL register value
        -- (0 = ADC passthrough, o_adc_valid 1 l_clk behind i_adc_valid;
        -- 1 = dechirped IF, o_adc_valid 7 l_clk behind), the ADC strobe
        -- counter's start offset vs the DAC one, and which o_adc_valid the
        -- cpack beat model calls the second of its 2-sample pair.
        if_sel     : string;
        adc_phase  : string;
        pack_phase : string;
        decim_sel  : string;
    end record t_tb_cfg;

    impure function decode (encoded_tb_config : string) return t_tb_cfg is
    begin
        return(
        ftw_start       => string(get(encoded_tb_config, "ftw_start")),
        ftw_slope       => string(get(encoded_tb_config, "ftw_slope")),
        chirp_len       => string(get(encoded_tb_config, "chirp_len")),
        triangle_en     => string(get(encoded_tb_config, "triangle_en")),
        tdm_en          => string(get(encoded_tb_config, "tdm_en")),
        capture_samples => string(get(encoded_tb_config, "capture_samples")),
        ftw_start_b     => string(get(encoded_tb_config, "ftw_start_b")),
        ftw_slope_b     => string(get(encoded_tb_config, "ftw_slope_b")),
        chirp_len_b     => string(get(encoded_tb_config, "chirp_len_b")),
        commit_at       => string(get(encoded_tb_config, "commit_at")),
        dechirp_dly     => string(get(encoded_tb_config, "dechirp_dly")),
        echo_delay      => string(get(encoded_tb_config, "echo_delay")),
        if_sel          => string(get(encoded_tb_config, "if_sel")),
        adc_phase       => string(get(encoded_tb_config, "adc_phase")),
        pack_phase      => string(get(encoded_tb_config, "pack_phase")),
        decim_sel       => string(get(encoded_tb_config, "decim_sel"))
        );
    end function decode;

    -- integer'value overflows VHDL's 32-bit SIGNED integer range for FTW/
    -- chirp_len values >= 2**31 (e.g. Python-side to_unsigned(x, 32) encodings
    -- up to 2**32-1). Accumulate the decimal digits in UNSIGNED arithmetic
    -- instead, truncating to 32 bits every step (equivalent to mod 2**32,
    -- matching the eventual to_unsigned(..., 32) target width).
    function f_dec_str_to_slv32 (s : string) return std_logic_vector is
        variable v_acc                 : unsigned(31 downto 0) := (others => '0');
        variable v_prod                : unsigned(63 downto 0);
    begin
        for i in s'range loop
            v_prod := resize(v_acc * to_unsigned(10, 32), 64) + to_unsigned(character'pos(s(i)) - character'pos('0'), 64);
            v_acc  := v_prod(31 downto 0);
        end loop;
        return std_logic_vector(v_acc);
    end function f_dec_str_to_slv32;

    function f_to_sl (v : natural) return std_logic is
    begin
        if v = 0 then
            return '0';
        else
            return '1';
        end if;
    end function f_to_sl;

    constant C_TB_CONFIG : t_tb_cfg := decode(G_TB_CONFIG);
    -- Clock period
    constant CLK_PERIOD_ADI9361 : time    := 16.28 ns;
    constant CLK_PERIOD_SYS     : time    := 10 ns;
    constant C_TIMEOUT          : time    := 1 us;
    constant C_DAC_VALID_PERIOD : natural := 16;
    constant C_ADC_VALID_PERIOD : natural := 16;
    -- dma-sync framing: start the ADC strobe counter deliberately out of phase
    -- with the DAC one. On hardware that offset is re-rolled at every start();
    -- the dechirp path survives it because delay_line's o_data_valid is a HELD
    -- LEVEL, so mixer_dechirp's w_sample_valid follows the RX strobe alone and
    -- does not need the two strobes to coincide. Must be < C_ADC_VALID_PERIOD.
    constant C_ADC_PHASE : natural := integer'value(C_TB_CONFIG.adc_phase);
    -- Which o_adc_valid the cpack model treats as the 2nd sample of its pair.
    constant C_PACK_PHASE : std_logic := f_to_sl(integer'value(C_TB_CONFIG.pack_phase));
    -- dechirp: tb echo shift-register. Depth must exceed any echo_delay used.
    constant C_ECHO_DEPTH : natural := 128;
    constant C_ECHO_DELAY : natural := integer'value(C_TB_CONFIG.echo_delay);
    -- strobe-drop: capture this many samples, then suppress i_dac_valid_0 for
    -- this many l_clk cycles (~12 DAC-strobe periods) before resuming.
    constant C_STROBE_DROP_K   : natural := 100;
    constant C_STROBE_DROP_GAP : natural := 200;
    -- decimate-chain: periods captured per section (passthrough, decimated).
    -- Must match K in decimate_reference.py's decimate_chain_checker.
    constant C_DECIMATE_CHAIN_K : natural := 4;
    -- Generics
    constant G_DATA_WIDTH      : natural := 16;
    constant G_DDS_INIT_FILE   : string  := output_path(runner_cfg) & "/dds_init.txt"; -- TODO this must be implemented in a script
    constant G_DECIM_INIT_FILE : string  := output_path(runner_cfg) & "/HBF_16";       -- decimate_reference.dump_coeffs() drops the static HBF_16_*.txt here
    -- Ports
    signal l_clk          : std_logic                                   := '0';
    signal s_axi_aclk     : std_logic                                   := '0';
    signal s_axi_aresetn  : std_logic                                   := '1';
    signal s_axi_araddr   : std_logic_vector(7 downto 0)                := (others => '0');
    signal s_axi_arprot   : std_logic_vector(2 downto 0)                := (others => '0');
    signal s_axi_arvalid  : std_logic                                   := '0';
    signal s_axi_arready  : std_logic                                   := '0';
    signal s_axi_rdata    : std_logic_vector(31 downto 0)               := (others => '0');
    signal s_axi_rvalid   : std_logic                                   := '0';
    signal s_axi_rresp    : std_logic_vector(1 downto 0)                := (others => '0');
    signal s_axi_rready   : std_logic                                   := '0';
    signal s_axi_awaddr   : std_logic_vector(7 downto 0)                := (others => '0');
    signal s_axi_awprot   : std_logic_vector(2 downto 0)                := (others => '0');
    signal s_axi_awvalid  : std_logic                                   := '0';
    signal s_axi_awready  : std_logic                                   := '0';
    signal s_axi_wdata    : std_logic_vector(31 downto 0)               := (others => '0');
    signal s_axi_wstrb    : std_logic_vector(3 downto 0)                := (others => '0');
    signal s_axi_wvalid   : std_logic                                   := '0';
    signal s_axi_wready   : std_logic                                   := '0';
    signal s_axi_bresp    : std_logic_vector(1 downto 0)                := (others => '0');
    signal s_axi_bvalid   : std_logic                                   := '0';
    signal s_axi_bready   : std_logic                                   := '0';
    signal i_adc_valid    : std_logic                                   := '0';
    signal i_adc_data_0   : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal i_adc_data_1   : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal i_adc_enable_0 : std_logic                                   := '0';
    signal i_adc_enable_1 : std_logic                                   := '0';
    signal i_adc_data_2   : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal i_adc_data_3   : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal i_adc_enable_2 : std_logic                                   := '0';
    signal i_adc_enable_3 : std_logic                                   := '0';
    signal o_adc_valid    : std_logic;
    signal o_adc_data_0   : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal o_adc_data_1   : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal o_adc_data_2   : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal o_adc_data_3   : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal o_adc_enable_0 : std_logic;
    signal o_adc_enable_1 : std_logic;
    signal o_adc_enable_2 : std_logic;
    signal o_adc_enable_3 : std_logic;
    signal i_dac_valid_0  : std_logic;
    signal i_dac_data_0   : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal i_dac_data_1   : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal o_dac_data_0   : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal o_dac_data_1   : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal i_tdd_sync     : std_logic := '0';
    signal o_dma_sync     : std_logic;
    signal o_tx_sel       : std_logic;
    signal i_dac_enable_0 : std_logic := '0'; -- mimics axi_ad9361 dac_enable_i0

    -- Tb
    signal tb_lclk_divider : unsigned(31 downto 0)                     := (others => '0');
    signal tb_dac_cnt      : natural range 0 to C_DAC_VALID_PERIOD - 1 := 0;
    signal tb_adc_cnt      : natural range 0 to C_ADC_VALID_PERIOD - 1 := C_ADC_PHASE;
    signal tb_dac_ramp     : signed(G_DATA_WIDTH - 1 downto 0)         := (others => '0');
    -- Sample-capture handshake (p_capture <-> main)
    signal tb_capture_en  : std_logic := '0'; -- main arms, p_capture obeys
    signal tb_capture_cnt : natural   := 0;   -- samples written so far (p_capture drives)
    -- strobe-drop: when '0', i_dac_valid_0 strobes are suppressed (the counter
    -- keeps running, so strobes resume in phase). Idle '1'.
    signal tb_strobe_en : std_logic := '1';
    -- dechirp: when '1', i_adc_data is an echo of o_dac_data and p_capture
    -- records o_adc_data_* on o_adc_valid instead of o_dac_data_* on i_dac_valid_0.
    type t_echo_sr is array (0 to C_ECHO_DEPTH - 1) of std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal tb_dechirp_mode : std_logic := '0';
    signal tb_echo_re      : t_echo_sr := (others => (others => '0'));
    signal tb_echo_im      : t_echo_sr := (others => (others => '0'));
    -- cpack / axi_dmac beat model (see p_beat_model). util_cpack packs 2
    -- samples into one 64-bit beat, so a beat happens on every 2nd
    -- o_adc_valid; tb_pack_2nd marks which one that is.
    signal tb_pack_2nd  : std_logic := C_PACK_PHASE;
    signal tb_beat_comb : std_logic := '0';
    signal tb_beat_reg  : std_logic := '0';
    -- o_dma_sync window grading: main arms tb_sync_check_en, p_sync_beat_check
    -- grades every o_dma_sync high-window it sees and counts them.
    signal tb_sync_check_en : std_logic := '0';
    signal tb_sync_windows  : natural   := 0;
    -- decimate-legs (I5 3.4 "Samples per leg"): valids between consecutive
    -- o_dma_sync RISING edges, one window per period (the IF_SEL=1 trigger is
    -- the PERIOD tag, not the leg tag, so a triangle window spans both legs).
    -- main sets tb_leg_expect and arms tb_leg_count_en; p_leg_count_check
    -- grades every closed window and counts them in tb_leg_windows.
    signal tb_leg_count_en : std_logic := '0';
    signal tb_leg_expect   : natural   := 0;
    signal tb_leg_windows  : natural   := 0;
    -- Functions
    -------------------------
    -- Procedures
    -------------------------
begin
    -- ==========================================================================
    l_clk      <= not l_clk after CLK_PERIOD_ADI9361/2;
    s_axi_aclk <= not s_axi_aclk after CLK_PERIOD_SYS/2;
    -- ==========================================================================
    fmcw_core_inst : entity work.fmcw_core
        generic map(
            G_DATA_WIDTH      => G_DATA_WIDTH,
            G_DDS_INIT_FILE   => G_DDS_INIT_FILE,
            G_DECIM_INIT_FILE => G_DECIM_INIT_FILE
        )
        port map
        (
            l_clk => l_clk,
            -- AXI4-LITE
            s_axi_aclk    => s_axi_aclk,
            s_axi_aresetn => s_axi_aresetn,
            s_axi_araddr  => s_axi_araddr,
            s_axi_arprot  => s_axi_arprot,
            s_axi_arvalid => s_axi_arvalid,
            s_axi_arready => s_axi_arready,
            s_axi_rdata   => s_axi_rdata,
            s_axi_rvalid  => s_axi_rvalid,
            s_axi_rresp   => s_axi_rresp,
            s_axi_rready  => s_axi_rready,
            s_axi_awaddr  => s_axi_awaddr,
            s_axi_awprot  => s_axi_awprot,
            s_axi_awvalid => s_axi_awvalid,
            s_axi_awready => s_axi_awready,
            s_axi_wdata   => s_axi_wdata,
            s_axi_wstrb   => s_axi_wstrb,
            s_axi_wvalid  => s_axi_wvalid,
            s_axi_wready  => s_axi_wready,
            s_axi_bresp   => s_axi_bresp,
            s_axi_bvalid  => s_axi_bvalid,
            s_axi_bready  => s_axi_bready,
            -- ADC
            i_adc_valid    => i_adc_valid,
            i_adc_data_0   => i_adc_data_0,
            i_adc_data_1   => i_adc_data_1,
            i_adc_enable_0 => i_adc_enable_0,
            i_adc_enable_1 => i_adc_enable_1,
            i_adc_data_2   => i_adc_data_2,
            i_adc_data_3   => i_adc_data_3,
            i_adc_enable_2 => i_adc_enable_2,
            i_adc_enable_3 => i_adc_enable_3,
            o_adc_valid    => o_adc_valid,
            o_adc_data_0   => o_adc_data_0,
            o_adc_data_1   => o_adc_data_1,
            o_adc_data_2   => o_adc_data_2,
            o_adc_data_3   => o_adc_data_3,
            o_adc_enable_0 => o_adc_enable_0,
            o_adc_enable_1 => o_adc_enable_1,
            o_adc_enable_2 => o_adc_enable_2,
            o_adc_enable_3 => o_adc_enable_3,
            -- DAC
            i_dac_valid_0 => i_dac_valid_0,
            i_dac_data_0  => i_dac_data_0,
            i_dac_data_1  => i_dac_data_1,
            o_dac_data_0  => o_dac_data_0,
            o_dac_data_1  => o_dac_data_1,
            -- TDD/DMA
            i_tdd_sync => i_tdd_sync,
            o_dma_sync => o_dma_sync,
            o_tx_sel   => o_tx_sel,
            -- Debug
            i_dac_enable_0 => i_dac_enable_0
        );

    -- ==========================================================================
    -- ADC / TDD stimulus
    -- i_adc_valid is a 1-in-C_ADC_VALID_PERIOD strobe (mirrors the tb_dac_cnt
    -- pattern) so the DUT's sample counter advances once per strobe, not once
    -- per l_clk. i_adc_data_* hold a static recognisable pattern so the
    -- passthrough can be asserted by value; enables and i_tdd_sync idle HIGH
    -- (i_tdd_sync HIGH matches TDD_DEFAULT_POL = 0b010).
    p_adc_data : process (l_clk)
    begin
        if rising_edge(l_clk) then
            if tb_adc_cnt = C_ADC_VALID_PERIOD - 1 then
                tb_adc_cnt <= 0;
            else
                tb_adc_cnt <= tb_adc_cnt + 1;
            end if;
        end if;
    end process;
    i_adc_valid <= '1' when tb_adc_cnt = 0 else
        '0';
    -- Normal tests: static recognisable pattern. dechirp: echo of o_dac_data,
    -- tapped C_ECHO_DELAY samples deep (see p_echo).
    i_adc_data_0 <= tb_echo_re(C_ECHO_DELAY - 1) when tb_dechirp_mode = '1' else
        x"1234";
    i_adc_data_1 <= tb_echo_im(C_ECHO_DELAY - 1) when tb_dechirp_mode = '1' else
        x"5678";
    i_adc_data_2 <= (others => '0');
    i_adc_data_3 <= (others => '0');
    -- dechirp echo: shift o_dac_data into the SR once per DAC strobe.
    p_echo : process (l_clk)
    begin
        if rising_edge(l_clk) then
            if i_dac_valid_0 = '1' then
                if ( or (o_dac_data_0) = 'U') or ( or (o_dac_data_0) = 'X') then
                    tb_echo_re <= std_logic_vector(to_unsigned(0, G_DATA_WIDTH)) & tb_echo_re(0 to C_ECHO_DEPTH - 2);
                else
                    tb_echo_re <= o_dac_data_0 & tb_echo_re(0 to C_ECHO_DEPTH - 2);
                end if;
                if ( or (o_dac_data_1) = 'U') or ( or (o_dac_data_1) = 'X') then
                    tb_echo_im <= std_logic_vector(to_unsigned(0, G_DATA_WIDTH)) & tb_echo_im(0 to C_ECHO_DEPTH - 2);
                else
                    tb_echo_im <= o_dac_data_1 & tb_echo_im(0 to C_ECHO_DEPTH - 2);
                end if;
            end if;
        end if;
    end process;
    i_adc_enable_0 <= '1';
    i_adc_enable_1 <= '1';
    i_adc_enable_2 <= '1';
    i_adc_enable_3 <= '1';
    i_tdd_sync     <= '1';
    -- ==========================================================================
    -- DAC data
    p_dac_data : process (l_clk)
    begin
        if rising_edge(l_clk) then
            tb_lclk_divider <= tb_lclk_divider + 1;
            if tb_dac_cnt = C_DAC_VALID_PERIOD - 1 then
                tb_dac_cnt  <= 0;
                tb_dac_ramp <= tb_dac_ramp + 1; -- advance once per DAC sample
            else
                tb_dac_cnt <= tb_dac_cnt + 1;
            end if;
            -- Ramp test pattern on the DAC inputs: I = ramp, Q = -ramp so the
            -- two channels stay easy to tell apart in a waveform dump. Wraps
            -- naturally every 2**G_DATA_WIDTH samples.
            i_dac_data_0 <= std_logic_vector(tb_dac_ramp);
            i_dac_data_1 <= std_logic_vector(-tb_dac_ramp);
        end if;
    end process;
    i_dac_valid_0 <= '1' when tb_dac_cnt = 0 and tb_strobe_en = '1' else
        '0';
    -- ==========================================================================
    -- cpack beat model + o_dma_sync window grading (I4 sync_src/IF_SEL hang).
    --
    -- axi_dmac with SYNC_TRANSFER_START only clears needs_sync on a beat that
    -- is ACCEPTED WITH SYNC HIGH IN THE SAME CYCLE (data_mover.v), and
    -- util_cpack emits one 64-bit beat per 2 samples. A one-sample-wide
    -- o_dma_sync therefore only starts the transfer if the pack phase happens
    -- to line up - and both the pack phase and the ADC/DAC strobe offset are
    -- re-rolled at every start(), so a run that worked in passthrough can miss
    -- every chirp boundary forever once IF_SEL moves o_adc_valid from 1 to 7
    -- cycles of latency. fmcw_core fixes it by holding o_dma_sync across two
    -- o_adc_valid strobes (+1 cycle); this models the consumer that has to see
    -- it. Beat cycle is modelled BOTH ways - on the 2nd valid itself and one
    -- l_clk later - because o_dma_sync must cover the accepting cycle whichever
    -- of the two data_mover actually samples on.
    p_beat_model : process (l_clk)
    begin
        if rising_edge(l_clk) then
            if o_adc_valid = '1' then
                tb_pack_2nd <= not tb_pack_2nd;
            end if;
            tb_beat_reg <= tb_beat_comb;
        end if;
    end process;
    tb_beat_comb <= o_adc_valid and tb_pack_2nd;

    p_sync_beat_check : process (l_clk)
        variable v_prev     : std_logic := '0';
        variable v_hit_comb : boolean   := false;
        variable v_hit_reg  : boolean   := false;
    begin
        if rising_edge(l_clk) then
            if tb_sync_check_en = '0' then
                v_hit_comb := false;
                v_hit_reg  := false;
            elsif o_dma_sync = '1' then
                if v_prev = '0' then
                    -- rising edge: a fresh window
                    v_hit_comb := false;
                    v_hit_reg  := false;
                end if;
                v_hit_comb := v_hit_comb or (tb_beat_comb = '1');
                v_hit_reg  := v_hit_reg or (tb_beat_reg = '1');
            elsif v_prev = '1' then
                -- falling edge: grade the window that just closed
                tb_sync_windows <= tb_sync_windows + 1;
                check(v_hit_comb,
                "o_dma_sync window " & integer'image(tb_sync_windows) &
                " overlapped no cpack beat (same-cycle model): the DMA would " &
                "never clear needs_sync");
                check(v_hit_reg,
                "o_dma_sync window " & integer'image(tb_sync_windows) &
                " overlapped no cpack beat (registered model): the DMA would " &
                "never clear needs_sync");
            end if;
            v_prev := o_dma_sync;
        end if;
    end process;

    -- decimate-legs: count o_adc_valid between o_dma_sync rising edges and
    -- grade each closed window against tb_leg_expect, skipping the first two
    -- (arm slack, then the window that starts mid-stream - guide 7.2's "first
    -- drop index" indexing applies here too).
    p_leg_count_check : process (l_clk)
        variable v_prev    : std_logic := '0';
        variable v_count   : natural   := 0;
        variable v_started : boolean   := false;
    begin
        if rising_edge(l_clk) then
            if tb_leg_count_en = '0' then
                v_count   := 0;
                v_prev    := '0';
                v_started := false;
            else
                if o_dma_sync = '1' and v_prev = '0' then
                    -- rising edge: a period boundary. Grade the window that
                    -- just closed (none on the very first edge after arming).
                    if v_started then
                        if tb_leg_windows >= 2 then
                            check(v_count = tb_leg_expect,
                            "decimate-legs window " & integer'image(tb_leg_windows) &
                            ": valids=" & integer'image(v_count) &
                            " vs expected=" & integer'image(tb_leg_expect));
                        end if;
                        tb_leg_windows <= tb_leg_windows + 1;
                    end if;
                    v_started := true;
                    v_count   := 0;
                end if;
                if o_adc_valid = '1' then
                    v_count := v_count + 1;
                end if;
                v_prev := o_dma_sync;
            end if;
        end if;
    end process;
    -- ==========================================================================
    -- Sample capture
    -- Runs independently of main so AXI transactions can proceed while the
    -- NCO/dechirp output is streaming. While tb_capture_en is high, every
    -- i_dac_valid_0 strobe appends "o_dac_data_0 o_dac_data_1 o_dma_sync o_tx_sel" to
    -- output_data.txt and bumps tb_capture_cnt. main arms it, polls
    -- tb_capture_cnt, and disarms. The o_dma_sync column is the period-framing
    -- marker (meaningful only when sync_src routes new_period to it); the
    -- Python parser ignores it unless the test opts in.
    p_capture : process (l_clk)
        file v_output_file : text open write_mode is output_path(runner_cfg) & "/output_data.txt";
        variable v_line    : line;
    begin
        if rising_edge(l_clk) then
            if tb_capture_en = '1' and tb_dechirp_mode = '1' then
                -- dechirp: IF output on o_adc_data_* / o_adc_valid, plus
                -- o_dma_sync as a 3rd column so a checker can locate the
                -- period boundary in the file instead of assuming the
                -- capture happened to be armed on it (decimate-chain).
                if o_adc_valid = '1' then
                    write(v_line, o_adc_data_0);
                    write(v_line, string'(" "));
                    write(v_line, o_adc_data_1);
                    write(v_line, string'(" "));
                    write(v_line, o_dma_sync);
                    writeline(v_output_file, v_line);
                    tb_capture_cnt <= tb_capture_cnt + 1;
                end if;
            elsif tb_capture_en = '1' and i_dac_valid_0 = '1' then
                write(v_line, o_dac_data_0);
                write(v_line, string'(" "));
                write(v_line, o_dac_data_1);
                write(v_line, string'(" "));
                write(v_line, o_dma_sync);
                write(v_line, string'(" "));
                write(v_line, o_tx_sel);
                writeline(v_output_file, v_line);
                tb_capture_cnt <= tb_capture_cnt + 1;
            end if;
        end if;
    end process;
    -- ==========================================================================
    main : process
        variable v_seed1, v_seed2 : positive := 999;
        impure function f_rand_int(
            min_val : integer := 0;
            max_val : integer := 10
        ) return integer is
            variable v_rand_f : real;
        begin
            uniform(v_seed1, v_seed2, v_rand_f);
            return min_val + integer(round(v_rand_f * real(max_val - min_val)));
        end function;

        procedure wait_clock (
            signal clk : std_logic;
            clk_ticks  : integer := 1
        ) is
        begin
            for i in 0 to clk_ticks - 1 loop
                wait until rising_edge(clk);
            end loop;
        end procedure;

        procedure axi_init is
        begin
            s_axi_araddr  <= (others => '0');
            s_axi_arprot  <= (others => '0');
            s_axi_arvalid <= '0';
            s_axi_rready  <= '0';
            s_axi_awaddr  <= (others => '0');
            s_axi_awprot  <= (others => '0');
            s_axi_awvalid <= '0';
            s_axi_wdata   <= (others => '0');
            s_axi_wstrb   <= (others => '0');
            s_axi_wvalid  <= '0';
            s_axi_bready  <= '0';
        end procedure;

        procedure axi_write (
            addr : in std_logic_vector;
            data : in std_logic_vector
        ) is
            variable v_rand_int : integer;
        begin
            -- ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
            -- ===========================================
            -- AXI4-LITE WRITE TRANSACTION TIMING DIAGRAM
            -- ===========================================
            --               __    __    __    __    __    __    __    __    __
            -- ACLK       __|  |__|  |__|  |__|  |__|  |__|  |__|  |__|  |__|  |__
            -- 
            --             __________ ____________________________________________
            -- AWADDR     <__ADDR0___X__________________ADDR1_____________________>
            --                        __________________
            -- AWVALID    ___________|                  |_________________________
            --                                    ______
            -- AWREADY   ________________________|      |_________________________
            --            ___________ ____________________________________________
            -- WDATA      ___________X______DATA__________________________________>
            --            ___________ ____________________________________________
            -- WSTRB      ___________X______STRB__________________________________>
            --                        __________________
            -- WVALID     ___________|                  |_________________________
            --                                    ______
            -- WREADY     _______________________|      |_________________________
            --            _____________________________ __________________________
            -- BRESP      _____________________________X__OKAY / SLVERR __________>
            --                                          __________________
            -- BVALID     _____________________________|                  |________
            --                                                   _________
            -- BREADY     ______________________________________|         |________
            -- 
            -- ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
            -------------------
            -- AWADDR/WDATA
            -------------------
            s_axi_awaddr  <= addr;
            s_axi_awvalid <= '1';

            -- RANDOM HICCUP
            v_rand_int := f_rand_int;
            for i in 0 to v_rand_int loop
                if (s_axi_awready = '1') then
                    s_axi_awvalid <= '0';
                end if;
                wait_clock(s_axi_aclk);
            end loop;

            s_axi_wdata  <= data;
            s_axi_wvalid <= '1';

            if (s_axi_awvalid = '1') then
                wait until s_axi_awready = '1' for C_TIMEOUT;
                assert s_axi_awready = '1' report "S_AXI_AWREADY erroneously still held LO" severity failure;
                s_axi_awvalid <= '0' after CLK_PERIOD_SYS;
                if (s_axi_wready = '0') then
                    -- WDATA
                    wait until s_axi_wready = '1' for C_TIMEOUT;
                end if;
                assert s_axi_wready = '1' report "S_AXI_WREADY erroneously still held LO" severity failure;
                s_axi_wvalid <= '0' after CLK_PERIOD_SYS;
            else
                -- WDATA
                wait until s_axi_wready = '1' for C_TIMEOUT;
                assert s_axi_wready = '1' report "S_AXI_WREADY erroneously still held LO" severity failure;
                wait_clock(s_axi_aclk);
                s_axi_wvalid <= '0';
            end if;
            ------------
            -- BRESP
            ------------
            -- RANDOM HICCUP
            v_rand_int := f_rand_int;
            wait_clock(s_axi_aclk, v_rand_int);
            if (s_axi_bvalid = '0') then
                wait until s_axi_bvalid = '1' for C_TIMEOUT;
                assert s_axi_bvalid = '1' report "S_AXI_BVALID erroneously still held LO" severity failure;
                assert s_axi_bresp = "00" report "S_AXI_BRESP reported SLVERR" severity failure;
                wait_clock(s_axi_aclk);
            end if;
            s_axi_bready <= '1';
            wait_clock(s_axi_aclk);
            s_axi_bready <= '0';
            wait_clock(s_axi_aclk);
            assert s_axi_bvalid = '0' report "S_AXI_BVALID erroneously still held HI" severity failure;
        end procedure;

        procedure axi_read (
            addr : in std_logic_vector
        ) is
            variable v_rand_int : integer;
        begin
            -- ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
            -- ===========================================
            -- AXI4-LITE READ TRANSACTION TIMING DIAGRAM
            -- ===========================================
            -- 
            --               __    __    __    __    __    __    __    __    __
            -- ACLK       __|  |__|  |__|  |__|  |__|  |__|  |__|  |__|  |__|  |__
            -- 
            --             ________________________________________________________
            -- ARADDR     <______________________  ADDR  __________________________>
            --                        __________________
            -- ARVALID    ___________|                  |__________________________
            --                                    ______
            -- ARREADY    _______________________|      |__________________________
            --            _____________________________ _________________ _________
            -- RDATA      _____________________________X_____ DATA ______X_________>
            --            _____________________________ _________________ _________
            -- RRESP      _____________________________X__ OKAY/SLVERR __X_________>
            --                                          __________________
            -- RVALID     _____________________________|                  |________
            --                                                   _________
            -- RREADY     ______________________________________|         |________
            -- 
            -- ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
            ------------------
            -- ARADDR
            ------------------
            s_axi_araddr  <= addr;
            s_axi_arvalid <= '1';
            if (s_axi_arready = '0') then
                wait until s_axi_arready = '1' for C_TIMEOUT;
                wait_clock(s_axi_aclk);
            end if;
            s_axi_arvalid <= '0';
            assert s_axi_arready = '1' report "S_AXI_ARREADY erroneously still held LO" severity failure;
            if (s_axi_rvalid = '0') then
                wait until s_axi_rvalid = '1' for C_TIMEOUT;
            end if;
            -- HICCUP
            v_rand_int := f_rand_int;
            wait_clock(s_axi_aclk, v_rand_int);
            assert s_axi_rvalid = '1' report "S_AXI_RVALID erroneously still held LO" severity failure;
            assert s_axi_rresp = "00" report "S_AXI_RRESP reported SLVERR" severity failure;
            --------------
            -- RREADY
            --------------
            s_axi_rready <= '1';
            wait_clock(s_axi_aclk);
            s_axi_rready <= '0';
            wait_clock(s_axi_aclk);
            assert s_axi_rvalid = '0' report "S_AXI_RVALID erroneously still held HI" severity failure;
        end procedure;

        variable v_integer : integer;
        variable v_ctrl    : integer;
        -- mux-sanity: one-l_clk-delayed snapshots of the passthrough inputs
        variable v_dac0, v_dac1                 : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        variable v_adc0, v_adc1, v_adc2, v_adc3 : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        variable v_tdd, v_aval                  : std_logic;
        variable v_aen0, v_aen1, v_aen2, v_aen3 : std_logic;
        variable v_a, v_b                       : unsigned(G_DATA_WIDTH - 1 downto 0);
        -- period-framing: expected CHIRP_COUNT delta over the capture window
        variable v_chirps : integer;
        variable v_period : integer;
        -- decimate-chain: decimated samples per period (see run("decimate-chain"))
        variable v_dec_period : integer;
    begin
        test_runner_setup(runner, runner_cfg);
        s_axi_aresetn <= '0';
        wait_clock(s_axi_aclk, 10);
        s_axi_aresetn <= '1';
        axi_init;
        if run("axi-auto") then
            info("Hello world!");
            -----------------------------
            -- 1. READ MAGIC -> 0x464D4335 ("FMC5", K7 TDM register map)
            -----------------------------
            axi_read(x"00");
            check(
            s_axi_rdata = x"464D4335",
            "Mismatch! Actual=" &
            to_hstring(s_axi_rdata) &
            " vs Expected=0x464D4335"
            );

            -----------------------------
            -- 2. W+R SPARE -> 0xCAFEBABE
            -----------------------------
            axi_write(x"08", x"CAFE_BABE");
            axi_read(x"08");
            check(
            s_axi_rdata = x"CAFE_BABE",
            "Mismatch! Actual=" &
            to_hstring(s_axi_rdata) &
            " vs Expected=0xCAFEBABE"
            );
            -----------------------------
            -- 3. READ UNMAPPED SPACE (0x30)
            --  Should not hang bus!
            -----------------------------
            axi_read(x"30");
            check(
            s_axi_rdata = x"DEAD_C0DE",
            "Mismatch! Actual=" &
            to_hstring(s_axi_rdata) &
            " vs Expected=0xDEADC0DE"
            );
            -----------------------------
            -- 3b. STATUS (0x34, RO): bit 0 tracks i_dac_enable_0 through the
            --     l_clk -> s_axi_aclk 2-FF sync.
            -----------------------------
            i_dac_enable_0 <= '0';
            wait_clock(s_axi_aclk, 4);
            axi_read(x"34");
            check(
            s_axi_rdata = x"0000_0000",
            "STATUS(dac_enable_0=0) Actual=" & to_hstring(s_axi_rdata) &
            " vs Expected=0x00000000"
            );
            i_dac_enable_0 <= '1';
            wait_clock(s_axi_aclk, 4);
            axi_read(x"34");
            check(
            s_axi_rdata = x"0000_0001",
            "STATUS(dac_enable_0=1) Actual=" & to_hstring(s_axi_rdata) &
            " vs Expected=0x00000001"
            );

            -----------------------------
            -- 3c. DECIMATE_SEL (0x28) RW 
            -----------------------------
            axi_write(x"28", x"0000_0001");
            axi_read(x"28");
            check(s_axi_rdata = x"0000_0001",
            "DECIMATE_SEL readback Actual=" & to_hstring(s_axi_rdata) &
            " vs Expected=0x00000001");
            wait_clock(s_axi_aclk, 4);

            axi_write(x"28", x"0000_0000");
            axi_read(x"28");
            check(s_axi_rdata = x"0000_0000",
            "DECIMATE_SEL readback Actual=" & to_hstring(s_axi_rdata) &
            " vs Expected=0x00000000");
            wait_clock(s_axi_aclk, 4);

            -----------------------------
            -- 4. WRITE CTRL = 0x0...01
            -- Enables ramp
            -----------------------------
            axi_write(x"04", x"0000_0001");
            axi_read(x"04");
            check(
            s_axi_rdata = x"0000_0001",
            "Mismatch! Actual=" &
            to_hstring(s_axi_rdata) &
            " vs Expected=0x0000_0001"
            );
            -- Check counter
            wait_clock(l_clk, 10);
            wait until rising_edge(s_axi_aclk);
            axi_read(x"0C");
            check(
            unsigned(s_axi_rdata) > 0,
            "Mismatch! Actual=" &
            integer'image(to_integer(unsigned(s_axi_rdata))) &
            " vs Expected > 0"
            );
            v_integer := to_integer(unsigned(s_axi_rdata));
            for i in 0 to 9 loop
                wait until rising_edge(i_adc_valid);
            end loop;
            wait until rising_edge(s_axi_aclk);
            axi_read(x"0C");
            check(
            unsigned(s_axi_rdata) >= v_integer + 9,
            "Mismatch! Actual=" &
            integer'image(to_integer(unsigned(s_axi_rdata))) &
            " vs Expected=" &
            integer'image(v_integer + 9)
            );
            check(
            unsigned(s_axi_rdata) < v_integer + 9 + (10 + 2),
            "Mismatch! Actual=" &
            integer'image(to_integer(unsigned(s_axi_rdata))) &
            " vs Expected=" &
            integer'image(v_integer + 9 + (10 + 2))
            );
            -----------------------------
            -- 5. WRITE CTRL = 0x0...00
            -- Disables ramp
            -----------------------------
            axi_write(x"04", x"0000_0000");
            axi_read(x"04");
            check(
            s_axi_rdata = x"0000_0000",
            "Mismatch! Actual=" &
            to_hstring(s_axi_rdata) &
            " vs Expected=0x0000_0000"
            );
            -- Check fake data: with the ramp disabled the core passes the ADC
            -- input straight through, so o_adc_data_0 must carry the static
            -- pattern driven by p_adc_data.
            wait_clock(l_clk);
            wait until o_adc_valid = '1' for C_TIMEOUT;
            for i in 0 to 9 loop
                wait until rising_edge(i_adc_valid);
            end loop;
            check(
            o_adc_data_0 = x"1234",
            "Mismatch! Actual=" &
            to_hstring(o_adc_data_0) &
            " vs Expected=0x1234"
            );
            -----------------------------
            -- 6. BACK-TO-BACK TRANSACTIONS
            -- No lockups!
            -----------------------------
            axi_read(x"00");
            axi_read(x"04");
            axi_read(x"08");
            axi_read(x"0C");
            axi_write(x"00", x"0000_0000");
            axi_write(x"04", x"0000_0000");
            axi_write(x"08", x"0000_0000");
            axi_write(x"0C", x"0000_0000");
        elsif run("auto") then
            -----------------------------
            -- Write setup
            -----------------------------
            axi_write(x"10", f_dec_str_to_slv32(C_TB_CONFIG.ftw_start));
            axi_write(x"14", f_dec_str_to_slv32(C_TB_CONFIG.ftw_slope));
            axi_write(x"18", f_dec_str_to_slv32(C_TB_CONFIG.chirp_len));
            v_ctrl := 0;
            if C_TB_CONFIG.triangle_en = "1" then
                v_ctrl := 8; -- CTRL_TRIANGLE_EN
            end if;
            axi_write(x"04", std_logic_vector(to_unsigned(v_ctrl, 32)));
            axi_write(x"20", x"0000_0001"); -- commit
            -----------------------------
            -- Enable NCO and route it to the DAC, keeping triangle_en.
            -----------------------------
            v_ctrl := 2 + 4; -- CTRL_NCO_EN | CTRL_TX_SRC
            if C_TB_CONFIG.triangle_en = "1" then
                v_ctrl := v_ctrl + 8;
            end if;
            axi_write(x"04", std_logic_vector(to_unsigned(v_ctrl, 32)));
            -----------------------------
            -- Mimic AD9361 DAC interface: p_capture latches o_dac_data on
            -- each i_dac_valid_0 strobe (period = C_DAC_VALID_PERIOD l_clk).
            -- The first strobe after nco_en triggers sample 0; by the next
            -- strobe the 7-stage pipeline has settled and sample 0 sits on
            -- o_dac_data_0/1. Arming right after a strobe makes p_capture
            -- skip that first (pre-pipeline) strobe and start on the next.
            -----------------------------
            wait until rising_edge(l_clk) and i_dac_valid_0 = '1';
            tb_capture_en <= '1';
            wait until tb_capture_cnt = integer'value(C_TB_CONFIG.capture_samples);
            tb_capture_en <= '0';
        elsif run("mux-sanity") then
            -- Two parts, both with the datapath in its
            -- reset/default routing:
            --   (a) CTRL = 0  -> every output port is a registered (one l_clk)
            --       passthrough of its input (fmcw_core.vhd:353-367).
            --   (b) ramp_en | rx_dbg_mux set together -> ramp_en wins, i.e.
            --       o_adc_data_0 follows the valid counter, not the debug bus

            -----------------------------
            -- (a) CTRL = 0: registered passthrough
            -----------------------------
            axi_write(x"04", x"0000_0000");
            wait_clock(l_clk, 4); -- let CTRL cross the p_cdc_a synchroniser

            for i in 0 to 3 loop
                -- snapshot the inputs at edge k ...
                wait until rising_edge(l_clk);
                v_dac0 := i_dac_data_0;
                v_dac1 := i_dac_data_1;
                v_tdd  := i_tdd_sync;
                v_aval := i_adc_valid;
                v_adc0 := i_adc_data_0;
                v_adc1 := i_adc_data_1;
                v_adc2 := i_adc_data_2;
                v_adc3 := i_adc_data_3;
                v_aen0 := i_adc_enable_0;
                v_aen1 := i_adc_enable_1;
                v_aen2 := i_adc_enable_2;
                v_aen3 := i_adc_enable_3;
                -- ... and check the outputs one l_clk later
                wait until rising_edge(l_clk);
                check(o_dac_data_0 = v_dac0,
                "DAC0 passthrough: " & to_hstring(o_dac_data_0) & " /= d1 " & to_hstring(v_dac0));
                check(o_dac_data_1 = v_dac1,
                "DAC1 passthrough: " & to_hstring(o_dac_data_1) & " /= d1 " & to_hstring(v_dac1));
                check(o_dma_sync = v_tdd, "o_dma_sync is not i_tdd_sync delayed one l_clk");
                check(o_adc_valid = v_aval, "o_adc_valid is not i_adc_valid delayed one l_clk");
                check(o_adc_data_0 = v_adc0,
                "ADC0 passthrough: " & to_hstring(o_adc_data_0) & " /= d1 " & to_hstring(v_adc0));
                check(o_adc_data_1 = v_adc1,
                "ADC1 passthrough: " & to_hstring(o_adc_data_1) & " /= d1 " & to_hstring(v_adc1));
                check(o_adc_data_2 = v_adc2,
                "ADC2 passthrough: " & to_hstring(o_adc_data_2) & " /= d1 " & to_hstring(v_adc2));
                check(o_adc_data_3 = v_adc3,
                "ADC3 passthrough: " & to_hstring(o_adc_data_3) & " /= d1 " & to_hstring(v_adc3));
                check(o_adc_enable_0 = v_aen0, "o_adc_enable_0 passthrough failed");
                check(o_adc_enable_1 = v_aen1, "o_adc_enable_1 passthrough failed");
                check(o_adc_enable_2 = v_aen2, "o_adc_enable_2 passthrough failed");
                check(o_adc_enable_3 = v_aen3, "o_adc_enable_3 passthrough failed");
            end loop;

            -----------------------------
            -- (b) ramp_en | rx_dbg_mux -> ramp wins
            -- Both sampled two l_clk after an i_adc_valid strobe (settled),
            -- exactly 20 strobes apart. The valid counter (ramp path)
            -- advances once per strobe, so o_adc_data_0 must move by +20.
            -- If rx_dbg_mux had won, o_adc_data_0 would be the (NCO-idle,
            -- non-counting) debug bus instead.
            -----------------------------
            axi_write(x"04", x"0000_0011"); -- CTRL_RAMP_EN | CTRL_RX_DBG_MUX
            wait_clock(l_clk, 4);

            wait until rising_edge(i_adc_valid);
            wait_clock(l_clk, 2);
            v_a := unsigned(o_adc_data_0);
            for i in 0 to 19 loop
                wait until rising_edge(i_adc_valid);
            end loop;
            wait_clock(l_clk, 2);
            v_b := unsigned(o_adc_data_0);
            check((v_b - v_a) = to_unsigned(20, G_DATA_WIDTH),
            "ramp_en must win over rx_dbg_mux: o_adc_data_0 moved by " &
            integer'image(to_integer(v_b - v_a)) & ", expected 20");
        elsif run("commit-atomicity") then
            -- Guide 3.1. Start on set A; partway through the capture write set
            -- B to FTW_START/SLOPE/SWEEP_LEN and pulse COMMIT. A sawtooth
            -- reconfigure must land atomically at the *next period boundary* -
            -- phase resets, r_ftw reloads FTW_START - so post_check's reference
            -- is A up to boundary k, B after. commit_at is chosen early in its
            -- period so the AXI burst + CDC finish with margin before k.
            -- (The "config latched while nco_en=0 is live from sample 0" half
            -- of 3.1 is already exercised by the auto test.)
            axi_write(x"10", f_dec_str_to_slv32(C_TB_CONFIG.ftw_start));
            axi_write(x"14", f_dec_str_to_slv32(C_TB_CONFIG.ftw_slope));
            axi_write(x"18", f_dec_str_to_slv32(C_TB_CONFIG.chirp_len));
            axi_write(x"04", x"0000_0000");                             -- sawtooth, NCO off
            axi_write(x"20", x"0000_0001");                             -- commit A
            axi_write(x"04", std_logic_vector(to_unsigned(2 + 4, 32))); -- CTRL_NCO_EN | CTRL_TX_SRC

            wait until rising_edge(l_clk) and i_dac_valid_0 = '1';
            tb_capture_en <= '1';

            wait until tb_capture_cnt = integer'value(C_TB_CONFIG.commit_at);
            axi_write(x"10", f_dec_str_to_slv32(C_TB_CONFIG.ftw_start_b));
            axi_write(x"14", f_dec_str_to_slv32(C_TB_CONFIG.ftw_slope_b));
            axi_write(x"18", f_dec_str_to_slv32(C_TB_CONFIG.chirp_len_b));
            -- 3.1 shadow readback: FTW_START (AXI-domain r_ftw_start) must
            -- already read back B, before the commit lands in the datapath.
            axi_read(x"10");
            check(s_axi_rdata = f_dec_str_to_slv32(C_TB_CONFIG.ftw_start_b),
            "FTW_START shadow readback: " & to_hstring(s_axi_rdata) & " /= B " &
            to_hstring(f_dec_str_to_slv32(C_TB_CONFIG.ftw_start_b)));
            axi_write(x"20", x"0000_0001"); -- commit B

            wait until tb_capture_cnt = integer'value(C_TB_CONFIG.capture_samples);
            tb_capture_en <= '0';
        elsif run("strobe-drop") then
            -- Guide check 5. Same NCO setup as "auto" (sawtooth), but partway
            -- through the capture i_dac_valid_0 is suppressed for
            -- C_STROBE_DROP_GAP l_clk cycles. i_dac_valid_0 is the chirp
            -- generator's only i_new_sample_request, so the captured sequence
            -- must be byte-identical to the gap-free reference -> post_check is
            -- reused unchanged. Phase / FTW / valid-counter drift during the
            -- gap shows up as mismatches from sample C_STROBE_DROP_K onward.
            axi_write(x"10", f_dec_str_to_slv32(C_TB_CONFIG.ftw_start));
            axi_write(x"14", f_dec_str_to_slv32(C_TB_CONFIG.ftw_slope));
            axi_write(x"18", f_dec_str_to_slv32(C_TB_CONFIG.chirp_len));
            v_ctrl := 0;
            if C_TB_CONFIG.triangle_en = "1" then
                v_ctrl := 8; -- CTRL_TRIANGLE_EN
            end if;
            axi_write(x"04", std_logic_vector(to_unsigned(v_ctrl, 32)));
            axi_write(x"20", x"0000_0001"); -- commit
            v_ctrl := 2 + 4;                -- CTRL_NCO_EN | CTRL_TX_SRC
            if C_TB_CONFIG.triangle_en = "1" then
                v_ctrl := v_ctrl + 8;
            end if;
            axi_write(x"04", std_logic_vector(to_unsigned(v_ctrl, 32)));

            wait until rising_edge(l_clk) and i_dac_valid_0 = '1';
            tb_capture_en <= '1';

            -- clean run up to the drop point
            wait until tb_capture_cnt = C_STROBE_DROP_K;
            -- suppress strobes for a stretch (counter keeps running, so they
            -- resume in phase), then let the capture finish
            tb_strobe_en <= '0';
            wait_clock(l_clk, C_STROBE_DROP_GAP);
            tb_strobe_en <= '1';
            wait until tb_capture_cnt = integer'value(C_TB_CONFIG.capture_samples);
            tb_capture_en <= '0';
        elsif run("period-framing") then
            -- Guide check 2: period framing + CHIRP_COUNT. Same sawtooth NCO
            -- run as "auto", plus CTRL_SYNC_SRC so o_dma_sync carries
            -- chirp_generator's new_period marker (p_capture logs it as the
            -- 3rd column; the Python post_check checks one uniformly spaced
            -- marker per period). CHIRP_COUNT (0x1C) is gray-coded across into
            -- s_axi_aclk; it is read with the NCO frozen (tb_strobe_en = '0',
            -- no i_new_sample_request) at both ends so the delta is exactly
            -- the number of periods produced during the capture window.
            tb_strobe_en <= '0';
            axi_write(x"10", f_dec_str_to_slv32(C_TB_CONFIG.ftw_start));
            axi_write(x"14", f_dec_str_to_slv32(C_TB_CONFIG.ftw_slope));
            axi_write(x"18", f_dec_str_to_slv32(C_TB_CONFIG.chirp_len));
            -- IF_SEL from the config: 0 keeps o_adc_valid one l_clk behind
            -- i_adc_valid, 1 routes it through mixer_dechirp (7 l_clk). The
            -- captured data column is o_dac_data either way, so the NCO
            -- bit-exact check and CHIRP_COUNT are unaffected - only the
            -- o_dma_sync / beat timing changes, which is the point.
            axi_write(x"2C", std_logic_vector(to_unsigned(
            integer'value(C_TB_CONFIG.if_sel), 32)));                        -- IF_SEL
            -- DECIMATE_SEL from the config (guide 3.4 "Sync at decimated
            -- rate"): live, not commit-latched, same as decimate-legs. With
            -- it set, o_adc_valid is 8x sparser (the decimated stream), which
            -- is exactly the case the cpack beat model + p_dma_sync_latch
            -- stretch (tb_sync_check_en below) has never run against before.
            axi_write(x"28", std_logic_vector(to_unsigned(
            integer'value(C_TB_CONFIG.decim_sel), 32)));                     -- DECIMATE_SEL
            v_ctrl := 0;
            if C_TB_CONFIG.triangle_en = "1" then
                v_ctrl := v_ctrl + 8; -- CTRL_TRIANGLE_EN
            end if;
            if C_TB_CONFIG.tdm_en = "1" then
                v_ctrl := v_ctrl + 64; -- CTRL_TDM_EN
            end if;
            axi_write(x"04", std_logic_vector(to_unsigned(v_ctrl, 32)));              -- mode bits, NCO off
            axi_write(x"20", x"0000_0001");                                           -- commit
            axi_write(x"04", std_logic_vector(to_unsigned(v_ctrl + 2 + 4 + 32, 32))); -- NCO_EN | TX_SRC | SYNC_SRC

            wait_clock(l_clk, 20); -- let the gray sync settle
            axi_read(x"1C");
            v_integer := to_integer(unsigned(s_axi_rdata)); -- CHIRP_COUNT baseline (NCO frozen -> 0)

            tb_sync_check_en <= '1';
            tb_strobe_en     <= '1';
            wait until rising_edge(l_clk) and i_dac_valid_0 = '1';
            tb_capture_en <= '1';
            wait until tb_capture_cnt = integer'value(C_TB_CONFIG.capture_samples);
            tb_capture_en <= '0';
            tb_strobe_en  <= '0'; -- freeze the NCO again

            -- i_adc_valid free-runs regardless of tb_strobe_en, so the last
            -- o_dma_sync window still closes on its own; give it room before
            -- disarming the grader, then prove the grader actually ran.
            wait_clock(l_clk, 4 * C_ADC_VALID_PERIOD);
            tb_sync_check_en <= '0';
            check(tb_sync_windows > 0,
            "o_dma_sync produced no gradeable window - the cpack beat check never ran");

            wait_clock(l_clk, 20);
            axi_read(x"1C");
            -- one new_period per period -> ceil(capture_samples / period), x2 legs for triangle, x2 for TDM
            v_period := integer'value(C_TB_CONFIG.chirp_len);
            if C_TB_CONFIG.triangle_en = "1" then
                v_period := 2 * v_period;
            end if;
            if C_TB_CONFIG.tdm_en = "1" then
                v_period := 2 * v_period;
            end if;
            v_chirps := (integer'value(C_TB_CONFIG.capture_samples) + v_period - 1) / v_period;
            check(to_integer(unsigned(s_axi_rdata)) - v_integer = v_chirps,
            "CHIRP_COUNT delta = " &
            integer'image(to_integer(unsigned(s_axi_rdata)) - v_integer) &
            ", expected " & integer'image(v_chirps));
        elsif run("dechirp") then
            -- Integration: NCO -> internal delay_line (DECHIRP_DLY) -> mixer ->
            -- IF_SEL mux -> o_adc_data. p_echo feeds i_adc_data an
            -- C_ECHO_DELAY-sample-delayed copy of o_dac_data, so the IF is a
            -- tone at the beat bin for residual = echo_delay - dechirp_dly - 2.
            -- Plumbing/spectral check (bit-exact numerics are mixer_dechirp_tb).
            tb_dechirp_mode <= '1';
            v_ctrl := 0;
            if C_TB_CONFIG.triangle_en = "1" then
                v_ctrl := 8; -- CTRL_TRIANGLE_EN
            end if;
            axi_write(x"10", f_dec_str_to_slv32(C_TB_CONFIG.ftw_start));
            axi_write(x"14", f_dec_str_to_slv32(C_TB_CONFIG.ftw_slope));
            axi_write(x"18", f_dec_str_to_slv32(C_TB_CONFIG.chirp_len));
            axi_write(x"24", std_logic_vector(to_unsigned(
            integer'value(C_TB_CONFIG.dechirp_dly), 32)));                       -- DECHIRP_DLY
            axi_write(x"2C", x"0000_0001");                                      -- IF_SEL = 1
            axi_write(x"04", std_logic_vector(to_unsigned(v_ctrl, 32)));         -- NCO off, triangle?
            axi_write(x"20", x"0000_0001");                                      -- commit (latches DECHIRP_DLY)
            axi_write(x"04", std_logic_vector(to_unsigned(v_ctrl + 2 + 4, 32))); -- NCO_EN | TX_SRC

            wait until rising_edge(l_clk) and o_adc_valid = '1';
            tb_capture_en <= '1';
            wait until tb_capture_cnt = integer'value(C_TB_CONFIG.capture_samples);
            tb_capture_en <= '0';
        elsif run("decimate-legs") then
            -- I5 3.4 "Samples per leg": chirp_len=262 in run.py is
            -- deliberately not a multiple of 8, so the decimator's restart
            -- absorbs an irregular gap every leg - this is the fork's one
            -- actual logic change (halfband_decimate_stage's restart
            -- branch), and IF_SEL=1/sync_src=1 puts o_dma_sync on the
            -- decimated stream's period tag, which is what
            -- p_leg_count_check windows against.
            tb_dechirp_mode <= '1';
            v_ctrl := 0;
            if C_TB_CONFIG.triangle_en = "1" then
                v_ctrl := v_ctrl + 8;
            end if;
            if C_TB_CONFIG.tdm_en = "1" then
                v_ctrl := v_ctrl + 64;
            end if;
            axi_write(x"10", f_dec_str_to_slv32(C_TB_CONFIG.ftw_start));
            axi_write(x"14", f_dec_str_to_slv32(C_TB_CONFIG.ftw_slope));
            axi_write(x"18", f_dec_str_to_slv32(C_TB_CONFIG.chirp_len));
            axi_write(x"24", std_logic_vector(to_unsigned(
            integer'value(C_TB_CONFIG.dechirp_dly), 32)));
            axi_write(x"28", std_logic_vector(to_unsigned(
            integer'value(C_TB_CONFIG.decim_sel), 32))); -- DECIMATE_SEL
            axi_write(x"2C", x"0000_0001");              -- IF_SEL = 1
            axi_write(x"04", std_logic_vector(to_unsigned(v_ctrl, 32)));
            axi_write(x"20", x"0000_0001"); -- COMMIT

            -- Expected valids per period window: chirp_len, /8 if the
            -- decimator is live, x2 for triangle, x2 for TDM (the period tag
            -- spans every leg).
            v_integer := integer'value(C_TB_CONFIG.chirp_len);
            if C_TB_CONFIG.decim_sel = "1" then
                v_integer := v_integer / 8;
            end if;
            if C_TB_CONFIG.triangle_en = "1" then
                v_integer := v_integer * 2;
            end if;
            if C_TB_CONFIG.tdm_en = "1" then
                v_integer := v_integer * 2;
            end if;
            tb_leg_expect   <= v_integer;
            tb_leg_count_en <= '1';

            -- nco_en | tx_src | sync_src, one write, after COMMIT and after
            -- tb_leg_count_en is armed so no early period tag is missed.
            axi_write(x"04", std_logic_vector(to_unsigned(v_ctrl + 2 + 4 + 32, 32)));

            -- 7 windows graded: discard the first 2 (arm slack, then the
            -- window that starts mid-stream), check the next 5.
            wait until tb_leg_windows = 7;
            tb_leg_count_en <= '0';
        elsif run("decimate-chain") then
            -- I5 3.4 "Chain bit-exact": DECIMATE_SEL is live (not
            -- commit-latched) and the NCO stream is exactly periodic, so
            -- this A/Bs the decimator against itself instead of modelling
            -- NCO+mixer - mixer_dechirp_tb already owns that numerics; what
            -- is unproven is the decimator in situ. Passthrough
            -- (decim_sel=0) then decimated (decim_sel=1), C_DECIMATE_CHAIN_K
            -- periods each, both appended to the same output_data.txt;
            -- decimate_chain_checker splits the two sections.
            tb_dechirp_mode <= '1';
            v_ctrl := 0;
            if C_TB_CONFIG.triangle_en = "1" then
                v_ctrl := 8; -- CTRL_TRIANGLE_EN
            end if;
            axi_write(x"10", f_dec_str_to_slv32(C_TB_CONFIG.ftw_start));
            axi_write(x"14", f_dec_str_to_slv32(C_TB_CONFIG.ftw_slope));
            axi_write(x"18", f_dec_str_to_slv32(C_TB_CONFIG.chirp_len));
            axi_write(x"24", std_logic_vector(to_unsigned(
            integer'value(C_TB_CONFIG.dechirp_dly), 32)));
            axi_write(x"28", x"0000_0000"); -- DECIMATE_SEL = 0 (passthrough)
            axi_write(x"2C", x"0000_0001"); -- IF_SEL = 1
            axi_write(x"04", std_logic_vector(to_unsigned(v_ctrl, 32)));
            axi_write(x"20", x"0000_0001");                                           -- COMMIT
            axi_write(x"04", std_logic_vector(to_unsigned(v_ctrl + 2 + 4 + 32, 32))); -- NCO_EN | TX_SRC | SYNC_SRC

            -- Period length in samples: raw (passthrough) and decimated.
            -- The decimated count MUST be computed per-leg (chirp_len/8)
            -- THEN doubled for triangle - not period_len/8, which
            -- floor-divides wrong whenever chirp_len isn't a multiple of 8
            -- (262/8=32/leg -> 64/period in triangle; floor(524/8)=65).
            v_integer    := integer'value(C_TB_CONFIG.chirp_len);
            v_dec_period := v_integer / 8;
            if C_TB_CONFIG.triangle_en = "1" then
                v_integer    := v_integer * 2;
                v_dec_period := v_dec_period * 2;
            end if;

            -- Phase 1: passthrough. Arm in the middle of a period - after a
            -- sync window has opened AND closed - so row 0 is unmarked and
            -- the first 0->1 edge in the o_dma_sync column is a whole
            -- boundary the checker can key off. K+1 periods are captured so
            -- at least K whole ones follow that boundary.
            wait until rising_edge(o_dma_sync);
            wait until falling_edge(o_dma_sync);
            tb_capture_en <= '1';
            wait until tb_capture_cnt = (C_DECIMATE_CHAIN_K + 1) * v_integer;
            tb_capture_en <= '0';

            -- Phase 2: decimated. DECIMATE_SEL is live, no COMMIT needed.
            -- Let the 2-flop sync land, then arm mid-period the same way, so
            -- no transitional sample from the switchover lands in the
            -- section and the first 0->1 edge is again a whole boundary.
            axi_write(x"28", x"0000_0001");
            wait_clock(l_clk, 20);
            wait until rising_edge(o_dma_sync);
            wait until falling_edge(o_dma_sync);
            tb_capture_en <= '1';
            wait until tb_capture_cnt = (C_DECIMATE_CHAIN_K + 1) * v_integer
            + (C_DECIMATE_CHAIN_K + 1) * v_dec_period;
            tb_capture_en <= '0';
        elsif run("ramp-reset") then
            -- I5 3.4 "Ramp reset": CTRL_RAMP_EN and CTRL_NCO_EN together -
            -- no earlier test writes both bits at once (every other ramp
            -- check runs with nco_en=0, every NCO/decimate check runs with
            -- ramp_en=0), so w_ramp_restart (nco_en AND the chirp_gen
            -- period tag, fmcw_core.vhd ~223) has never actually fired in
            -- simulation before this config. Guide 3.2's failure mode is a
            -- REGISTERED instead of combinational w_ramp_value: it still
            -- steps by 8 through the decimator (passes board step 7.1) and
            -- only shows up as a wrong FABRIC_FRAME_TRIM in 7.2 - so this
            -- checks the VALUE at the tag, not just the step size.
            --
            -- Same two-section capture shape as decimate-chain (passthrough
            -- then live DECIMATE_SEL, one run), reusing _dl_*'s chirp_len =
            -- 262 (not a multiple of 8, same irregular-gap restart) and
            -- C_DECIMATE_CHAIN_K. The passthrough section is graded
            -- directly by post_check (it IS the RTL region under test, and
            -- the decimator never touches it); the decimated section is
            -- hand-checked against decimate_chain_checker's golden model
            -- rather than a "step 8 except at the tag" rule - the ramp
            -- genuinely resets to 0 every leg (unlike decimate_reference's
            -- own test_c, which ramps monotonically and never wraps), and
            -- the un-cleared filter history leaves several samples of real
            -- non-"+8" transient after every tag, not just one - see
            -- run.py's ramp_reset_post_check for the measured shape of it.
            tb_dechirp_mode <= '1';
            axi_write(x"10", f_dec_str_to_slv32(C_TB_CONFIG.ftw_start));
            axi_write(x"14", f_dec_str_to_slv32(C_TB_CONFIG.ftw_slope));
            axi_write(x"18", f_dec_str_to_slv32(C_TB_CONFIG.chirp_len));
            axi_write(x"28", x"0000_0000"); -- DECIMATE_SEL = 0 (passthrough first)
            axi_write(x"2C", x"0000_0000"); -- IF_SEL = 0 (ramp_en outranks it anyway)
            axi_write(x"04", x"0000_0000"); -- CTRL pre-commit: sawtooth, no triangle_en
            axi_write(x"20", x"0000_0001"); -- COMMIT
            axi_write(x"04", std_logic_vector(to_unsigned(1 + 2 + 4 + 32, 32))); -- RAMP_EN | NCO_EN | TX_SRC | SYNC_SRC

            v_integer := integer'value(C_TB_CONFIG.chirp_len);

            -- Phase 1: passthrough (raw ramp). Arm mid-period, same
            -- discipline as decimate-chain, so row 0 is unmarked and the
            -- first 0->1 edge in the o_dma_sync column is a whole boundary.
            wait until rising_edge(o_dma_sync);
            wait until falling_edge(o_dma_sync);
            tb_capture_en <= '1';
            wait until tb_capture_cnt = (C_DECIMATE_CHAIN_K + 1) * v_integer;
            tb_capture_en <= '0';

            -- Phase 2: decimated. DECIMATE_SEL is live, no COMMIT needed.
            axi_write(x"28", x"0000_0001");
            wait_clock(l_clk, 20);
            wait until rising_edge(o_dma_sync);
            wait until falling_edge(o_dma_sync);
            tb_capture_en <= '1';
            wait until tb_capture_cnt = (C_DECIMATE_CHAIN_K + 1) * v_integer
            + (C_DECIMATE_CHAIN_K + 1) * (v_integer / 8);
            tb_capture_en <= '0';
        end if;
        test_runner_cleanup(runner);
    end process main;
    -- ==========================================================================
end;