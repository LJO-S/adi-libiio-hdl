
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
        capture_samples : string;
    end record t_tb_cfg;

    impure function decode (encoded_tb_config : string) return t_tb_cfg is
    begin
        return(
        ftw_start       => string(get(encoded_tb_config, "ftw_start")),
        ftw_slope       => string(get(encoded_tb_config, "ftw_slope")),
        chirp_len       => string(get(encoded_tb_config, "chirp_len")),
        triangle_en     => string(get(encoded_tb_config, "triangle_en")),
        capture_samples => string(get(encoded_tb_config, "capture_samples"))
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

    constant C_TB_CONFIG : t_tb_cfg := decode(G_TB_CONFIG);
    -- Clock period
    constant CLK_PERIOD_ADI9361 : time := 16.28 ns;
    constant CLK_PERIOD_SYS     : time := 10 ns;
    constant C_TIMEOUT          : time := 1 us;
    constant C_DAC_VALID_PERIOD : natural := 16;
    -- Generics
    constant G_DATA_WIDTH    : natural := 16;
    constant G_DDS_INIT_FILE : string  := output_path(runner_cfg) & "/dds_init.txt"; -- TODO this must be implemented in a script
    -- Ports
    signal l_clk          : std_logic := '0';
    signal s_axi_aclk     : std_logic := '0';
    signal s_axi_aresetn  : std_logic := '1';
    signal s_axi_araddr   : std_logic_vector(7 downto 0);
    signal s_axi_arprot   : std_logic_vector(2 downto 0);
    signal s_axi_arvalid  : std_logic;
    signal s_axi_arready  : std_logic;
    signal s_axi_rdata    : std_logic_vector(31 downto 0);
    signal s_axi_rvalid   : std_logic;
    signal s_axi_rresp    : std_logic_vector(1 downto 0);
    signal s_axi_rready   : std_logic;
    signal s_axi_awaddr   : std_logic_vector(7 downto 0);
    signal s_axi_awprot   : std_logic_vector(2 downto 0);
    signal s_axi_awvalid  : std_logic;
    signal s_axi_awready  : std_logic;
    signal s_axi_wdata    : std_logic_vector(31 downto 0);
    signal s_axi_wstrb    : std_logic_vector(3 downto 0);
    signal s_axi_wvalid   : std_logic;
    signal s_axi_wready   : std_logic;
    signal s_axi_bresp    : std_logic_vector(1 downto 0);
    signal s_axi_bvalid   : std_logic;
    signal s_axi_bready   : std_logic;
    signal i_adc_valid    : std_logic;
    signal i_adc_data_0   : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal i_adc_data_1   : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal i_adc_enable_0 : std_logic;
    signal i_adc_enable_1 : std_logic;
    signal i_adc_data_2   : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal i_adc_data_3   : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal i_adc_enable_2 : std_logic;
    signal i_adc_enable_3 : std_logic;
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
    signal i_dac_data_0   : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal i_dac_data_1   : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal o_dac_data_0   : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal o_dac_data_1   : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal i_tdd_sync     : std_logic;
    signal o_dma_sync     : std_logic;

    -- Tb
    signal tb_lclk_divider : unsigned(31 downto 0) := (others => '0');
    signal tb_dac_cnt      : natural range 0 to C_DAC_VALID_PERIOD - 1 := 0;
    signal tb_dac_ramp     : signed(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    -- Sample-capture handshake (p_capture <-> main)
    signal tb_capture_en   : std_logic := '0'; -- main arms, p_capture obeys
    signal tb_capture_cnt  : natural   := 0;   -- samples written so far (p_capture drives)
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
            G_DATA_WIDTH    => G_DATA_WIDTH,
            G_DDS_INIT_FILE => G_DDS_INIT_FILE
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
            o_dma_sync => o_dma_sync
        );

    -- ==========================================================================
    -- ADC data
    p_adc_data : process (l_clk)
    begin
        if rising_edge(l_clk) then
            null;
        end if;
    end process;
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
    i_dac_valid_0 <= '1' when tb_dac_cnt = 0 else '0';
    -- ==========================================================================
    -- Sample capture
    -- Runs independently of main so AXI transactions can proceed while the
    -- NCO/dechirp output is streaming. While tb_capture_en is high, every
    -- i_dac_valid_0 strobe appends "o_dac_data_0 o_dac_data_1" to
    -- output_data.txt and bumps tb_capture_cnt. main arms it, polls
    -- tb_capture_cnt, and disarms.
    p_capture : process (l_clk)
        file v_output_file  : text open write_mode is output_path(runner_cfg) & "/output_data.txt";
        variable v_line     : line;
    begin
        if rising_edge(l_clk) then
            if tb_capture_en = '1' and i_dac_valid_0 = '1' then
                write(v_line, o_dac_data_0);
                write(v_line, string'(" "));
                write(v_line, o_dac_data_1);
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
    begin
        test_runner_setup(runner, runner_cfg);
        wait_clock(s_axi_aclk, 10);
        s_axi_aresetn <= '1';
        axi_init;
        if run("axi-auto") then
            info("Hello world!");
            -----------------------------
            -- 1. READ MAGIC -> 0x464D4331
            -----------------------------
            axi_read(x"00");
            check(
            s_axi_rdata = x"464D4331",
            "Mismatch! Actual=" &
            to_hstring(s_axi_rdata) &
            " vs Expected=0x464D4331"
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
            -- 3. READ UNMAPPED SPACE (0x10)
            --  Should not hang bus!
            -----------------------------
            axi_read(x"28");
            check(
            s_axi_rdata = x"DEAD_C0DE",
            "Mismatch! Actual=" &
            to_hstring(s_axi_rdata) &
            " vs Expected=0xDEADC0DE"
            );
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
                wait until rising_edge(i_adc_valid
                );
            end loop;
            wait until rising_edge(s_axi_aclk);
            axi_read(x"0C");
            check(
            unsigned(s_axi_rdata) > v_integer + 10,
            "Mismatch! Actual=" &
            integer'image(to_integer(unsigned(s_axi_rdata))) &
            " vs Expected=" &
            integer'image(v_integer + 10)
            );
            check(
            unsigned(s_axi_rdata) < v_integer + 10 + (10 + 2),
            "Mismatch! Actual=" &
            integer'image(to_integer(unsigned(s_axi_rdata))) &
            " vs Expected=" &
            integer'image(v_integer + 10)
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
            -- Check fake data
            wait_clock(l_clk);
            wait until o_adc_valid = '1' for C_TIMEOUT;
            v_integer := to_integer(unsigned(o_adc_data_0));
            for i in 0 to 9 loop
                wait until rising_edge(i_adc_valid);
            end loop;
            check(
            unsigned(o_adc_data_0) = v_integer,
            "Mismatch! Actual=" &
            integer'image(to_integer(unsigned(o_adc_data_0))) &
            " vs Expected=" &
            integer'image(v_integer)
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
        elsif run("commit-atomicity") then
            null;
        elsif run("strobe-drop") then
            null;
        end if;
        test_runner_cleanup(runner);
    end process main;
    -- ==========================================================================
end;