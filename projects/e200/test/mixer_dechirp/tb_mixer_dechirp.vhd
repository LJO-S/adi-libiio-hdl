
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.textio.all;
--
library vunit_lib;
context vunit_lib.vunit_context;

entity mixer_dechirp_tb is
    generic (
        runner_cfg  : string;
        G_TB_CONFIG : string
    );
end;

architecture bench of mixer_dechirp_tb is
    -- --------------------
    -- Config
    -- --------------------
    type t_tb_cfg is record
        delay           : string;
        capture_samples : string;
        delay2          : string; -- retune target (= delay when unused)
        retune_at       : string; -- captured-sample count to pulse i_ctrl_delay_valid; 0 = never
        skip_at         : string; -- captured-sample count to drop i_rx_data_valid; 0 = never
        skip_len        : string; -- l_clk cycles to hold i_rx_data_valid low
    end record t_tb_cfg;

    impure function decode (encoded_tb_config : string) return t_tb_cfg is
    begin
        return(
        delay           => string(get(encoded_tb_config, "delay")),
        capture_samples => string(get(encoded_tb_config, "capture_samples")),
        delay2          => string(get(encoded_tb_config, "delay2")),
        retune_at       => string(get(encoded_tb_config, "retune_at")),
        skip_at         => string(get(encoded_tb_config, "skip_at")),
        skip_len        => string(get(encoded_tb_config, "skip_len"))
        );
    end function decode;

    constant C_TB_CONFIG : t_tb_cfg := decode(G_TB_CONFIG);
    constant C_DELAY2    : integer  := integer'value(C_TB_CONFIG.delay2);
    constant C_RETUNE_AT : integer  := integer'value(C_TB_CONFIG.retune_at);
    constant C_SKIP_AT   : integer  := integer'value(C_TB_CONFIG.skip_at);
    constant C_SKIP_LEN  : integer  := integer'value(C_TB_CONFIG.skip_len);
    -- Clock
    constant CLK_PERIOD : time := 16.28 ns;
    -- Strobe-drop: capture this many valid samples, then suppress valid for
    -- this many l_clk cycles before resuming.
    constant C_STROBE_DROP_K   : natural := 100;
    constant C_STROBE_DROP_GAP : natural := 200;
    -- Generics
    constant G_DATA_WIDTH : integer := 16;
    constant G_MAX_DELAY  : integer := 256;
    -- Ports
    signal clk                : std_logic                                                             := '0';
    signal reset              : std_logic                                                             := '0';
    signal i_ctrl_delay       : std_logic_vector(integer(ceil(log2(real(G_MAX_DELAY)))) - 1 downto 0) := (others => '0');
    signal i_ctrl_delay_valid : std_logic                                                             := '0';
    signal i_tx_data_re       : std_logic_vector(G_DATA_WIDTH - 1 downto 0)                           := (others => '0');
    signal i_tx_data_im       : std_logic_vector(G_DATA_WIDTH - 1 downto 0)                           := (others => '0');
    signal i_tx_data_valid    : std_logic                                                             := '0';
    signal i_rx_data_re       : std_logic_vector(G_DATA_WIDTH - 1 downto 0)                           := (others => '0');
    signal i_rx_data_im       : std_logic_vector(G_DATA_WIDTH - 1 downto 0)                           := (others => '0');
    signal i_rx_data_valid    : std_logic                                                             := '0';
    signal o_if_data_re       : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal o_if_data_im       : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal o_if_data_valid    : std_logic;
    -- TB control
    signal tb_stim_en       : std_logic := '0';
    signal tb_strobe_en     : std_logic := '1';
    signal tb_dirty_gap     : std_logic := '0'; -- drive garbage on the buses while valid='0'
    signal tb_rx_valid_mask : std_logic := '1'; -- valid-skip: gate RX valid only, buses keep flowing
    signal tb_capture_en    : std_logic := '0';
    signal tb_capture_cnt   : natural   := 0;
begin
    -- ==========================================================================
    clk <= not clk after CLK_PERIOD/2;
    -- ==========================================================================
    mixer_dechirp_inst : entity work.mixer_dechirp
        generic map(
            G_DATA_WIDTH => G_DATA_WIDTH,
            G_MAX_DELAY  => G_MAX_DELAY
        )
        port map
        (
            clk                => clk,
            reset              => reset,
            i_ctrl_delay       => i_ctrl_delay,
            i_ctrl_delay_valid => i_ctrl_delay_valid,
            i_tx_data_re       => i_tx_data_re,
            i_tx_data_im       => i_tx_data_im,
            i_tx_data_tag      => (others => '0'), -- this tb doesn't exercise tag propagation
            i_tx_data_valid    => i_tx_data_valid,
            i_rx_data_re       => i_rx_data_re,
            i_rx_data_im       => i_rx_data_im,
            i_rx_data_valid    => i_rx_data_valid,
            o_if_data_re       => o_if_data_re,
            o_if_data_im       => o_if_data_im,
            o_if_data_valid    => o_if_data_valid
        );
    -- ==========================================================================
    -- Stimulus: read TX/RX from file, one sample per clock while tb_stim_en='1'.
    -- Format: "TX_RE TX_IM RX_RE RX_IM" (16-bit binary per field).
    p_stimulus : process (clk)
        file v_stim_file : text open read_mode is output_path(runner_cfg) & "/stimulus.txt";
        variable v_line  : line;
        variable v_tx_re : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        variable v_tx_im : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        variable v_rx_re : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        variable v_rx_im : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    begin
        if rising_edge(clk) then
            if tb_stim_en = '1' and not endfile(v_stim_file) then
                if tb_strobe_en = '1' then
                    readline(v_stim_file, v_line);
                    read(v_line, v_tx_re);
                    read(v_line, v_tx_im);
                    read(v_line, v_rx_re);
                    read(v_line, v_rx_im);
                    i_tx_data_re <= v_tx_re;
                    i_tx_data_im <= v_tx_im;
                    i_rx_data_re <= v_rx_re;
                    i_rx_data_im <= v_rx_im;
                elsif tb_dirty_gap = '1' then
                    -- Bus moves every clock while valid='0'; a correct datapath
                    -- ignores it (input-hold latches only on a sample pair).
                    i_tx_data_re <= std_logic_vector(unsigned(i_tx_data_re) + 1);
                    i_tx_data_im <= std_logic_vector(unsigned(i_tx_data_im) + 3);
                    i_rx_data_re <= std_logic_vector(unsigned(i_rx_data_re) - 7);
                    i_rx_data_im <= not i_rx_data_im;
                end if;
                -- valid follows strobe_en; data holds (or churns) during the gap.
                -- valid-skip drops RX valid only (tb_rx_valid_mask) - the buses
                -- and TX valid keep flowing.
                i_tx_data_valid <= tb_strobe_en;
                i_rx_data_valid <= tb_strobe_en and tb_rx_valid_mask;
            else
                i_tx_data_re    <= (others => '0');
                i_tx_data_im    <= (others => '0');
                i_rx_data_re    <= (others => '0');
                i_rx_data_im    <= (others => '0');
                i_tx_data_valid <= '0';
                i_rx_data_valid <= '0';
            end if;
        end if;
    end process;
    -- ==========================================================================
    -- Capture IF output on o_if_data_valid
    p_capture : process (clk)
        file v_output_file : text open write_mode is output_path(runner_cfg) & "/output_data.txt";
        variable v_line    : line;
    begin
        if rising_edge(clk) then
            if tb_capture_en = '1' and o_if_data_valid = '1' then
                write(v_line, o_if_data_re);
                write(v_line, string'(" "));
                write(v_line, o_if_data_im);
                writeline(v_output_file, v_line);
                tb_capture_cnt <= tb_capture_cnt + 1;
            end if;
        end if;
    end process;
    -- ==========================================================================
    main : process
        procedure wait_clock (
            signal s_clk : std_logic;
            clk_ticks    : integer := 1
        ) is
        begin
            for i in 0 to clk_ticks - 1 loop
                wait until rising_edge(s_clk);
            end loop;
        end procedure;
    begin
        test_runner_setup(runner, runner_cfg);
        if run("auto") then
            -- Reset
            reset <= '1';
            wait_clock(clk, 2);
            reset <= '0';
            wait_clock(clk);
            -- Set delay
            i_ctrl_delay <= std_logic_vector(to_unsigned(
                integer'value(C_TB_CONFIG.delay),
                i_ctrl_delay'length
                ));
            i_ctrl_delay_valid <= '1';
            wait_clock(clk);
            i_ctrl_delay_valid <= '0';
            wait_clock(clk);
            -- Start stimulus + capture
            tb_stim_en    <= '1';
            tb_capture_en <= '1';
            -- delay-retune: rewrite i_ctrl_delay mid-capture, one pulse, no stall.
            if C_RETUNE_AT > 0 then
                wait until tb_capture_cnt >= C_RETUNE_AT;
                i_ctrl_delay       <= std_logic_vector(to_unsigned(C_DELAY2, i_ctrl_delay'length));
                i_ctrl_delay_valid <= '1';
                wait_clock(clk);
                i_ctrl_delay_valid <= '0';
            end if;
            -- valid-skip: drop RX valid for a stretch; TX valid + buses keep going.
            if C_SKIP_AT > 0 then
                wait until tb_capture_cnt >= C_SKIP_AT;
                tb_rx_valid_mask <= '0';
                wait_clock(clk, C_SKIP_LEN);
                tb_rx_valid_mask <= '1';
            end if;
            -- Wait for enough captured samples
            wait until tb_capture_cnt >= integer'value(C_TB_CONFIG.capture_samples);
            tb_capture_en <= '0';
            tb_stim_en    <= '0';
        elsif run("strobe-drop") then
            -- Same setup as auto, but suppress valid for a stretch mid-capture
            -- AND churn the buses during the gap (tb_dirty_gap). A correct
            -- datapath ignores everything under valid='0', so the captured
            -- output is bit-identical to the gap-free reference.
            reset <= '1';
            wait_clock(clk, 2);
            reset <= '0';
            wait_clock(clk);
            i_ctrl_delay <= std_logic_vector(to_unsigned(
                integer'value(C_TB_CONFIG.delay),
                i_ctrl_delay'length
                ));
            i_ctrl_delay_valid <= '1';
            wait_clock(clk);
            i_ctrl_delay_valid <= '0';
            wait_clock(clk);
            tb_stim_en    <= '1';
            tb_capture_en <= '1';
            -- Clean run up to the drop point
            wait until tb_capture_cnt >= C_STROBE_DROP_K;
            -- Suppress strobes for a stretch, churning the buses meanwhile
            tb_dirty_gap <= '1';
            tb_strobe_en <= '0';
            wait_clock(clk, C_STROBE_DROP_GAP);
            tb_strobe_en <= '1';
            tb_dirty_gap <= '0';
            -- Let capture finish
            wait until tb_capture_cnt >= integer'value(C_TB_CONFIG.capture_samples);
            tb_capture_en <= '0';
            tb_stim_en    <= '0';
        end if;
        test_runner_cleanup(runner);
    end process main;
    -- ==========================================================================
end;
