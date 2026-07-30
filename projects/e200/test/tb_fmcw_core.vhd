
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
--
library vunit_lib;
context vunit_lib.vunit_context;

entity fmcw_core_tb is
    generic (
        runner_cfg : string
    );
end;

architecture bench of fmcw_core_tb is
    -- Clock period
    constant CLK_PERIOD_ADI9361 : time := 16.28 ns;
    constant CLK_PERIOD_SYS     : time := 10 ns;
    constant C_TIMEOUT          : time := 1 us;
    -- Generics
    constant G_DATA_WIDTH : natural := 16;
    -- Ports
    signal l_clk         : std_logic := '0';
    signal s_axi_aclk    : std_logic := '0';
    signal s_axi_aresetn : std_logic := '0';
    signal s_axi_araddr  : std_logic_vector(7 downto 0);
    signal s_axi_arprot  : std_logic_vector(2 downto 0);
    signal s_axi_arvalid : std_logic;
    signal s_axi_arready : std_logic;
    signal s_axi_rdata   : std_logic_vector(31 downto 0);
    signal s_axi_rvalid  : std_logic;
    signal s_axi_rresp   : std_logic_vector(1 downto 0);
    signal s_axi_rready  : std_logic;
    signal s_axi_awaddr  : std_logic_vector(7 downto 0);
    signal s_axi_awprot  : std_logic_vector(2 downto 0);
    signal s_axi_awvalid : std_logic;
    signal s_axi_awready : std_logic;
    signal s_axi_wdata   : std_logic_vector(31 downto 0);
    signal s_axi_wstrb   : std_logic_vector(3 downto 0);
    signal s_axi_wvalid  : std_logic;
    signal s_axi_wready  : std_logic;
    signal s_axi_bresp   : std_logic_vector(1 downto 0);
    signal s_axi_bvalid  : std_logic;
    signal s_axi_bready  : std_logic;
    signal i_valid       : std_logic;
    signal i_data_0      : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal i_data_1      : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal i_enable_0    : std_logic;
    signal i_enable_1    : std_logic;
    signal i_data_2      : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal i_data_3      : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal i_enable_2    : std_logic;
    signal i_enable_3    : std_logic;
    signal o_valid       : std_logic;
    signal o_data_0      : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal o_data_1      : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal o_data_2      : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal o_data_3      : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal o_enable_0    : std_logic;
    signal o_enable_1    : std_logic;
    signal o_enable_2    : std_logic;
    signal o_enable_3    : std_logic;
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
            G_DATA_WIDTH => G_DATA_WIDTH
        )
        port map
        (
            l_clk         => l_clk,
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
            i_valid       => i_valid,
            i_data_0      => i_data_0,
            i_data_1      => i_data_1,
            i_enable_0    => i_enable_0,
            i_enable_1    => i_enable_1,
            i_data_2      => i_data_2,
            i_data_3      => i_data_3,
            i_enable_2    => i_enable_2,
            i_enable_3    => i_enable_3,
            o_valid       => o_valid,
            o_data_0      => o_data_0,
            o_data_1      => o_data_1,
            o_data_2      => o_data_2,
            o_data_3      => o_data_3,
            o_enable_0    => o_enable_0,
            o_enable_1    => o_enable_1,
            o_enable_2    => o_enable_2,
            o_enable_3    => o_enable_3
        );
    -- ==========================================================================
    -- INPUT DATA
    process (l_clk)
    begin
        if rising_edge(l_clk) then
            i_enable_0 <= '1';
            i_enable_1 <= '1';
            i_enable_2 <= '1';
            i_enable_3 <= '1';
            if (i_valid = '0') then
                i_valid  <= '1';
                i_data_0 <= std_logic_vector(unsigned(i_data_0));
                i_data_1 <= std_logic_vector(unsigned(i_data_1) + 1);
                i_data_2 <= std_logic_vector(unsigned(i_data_2) + 1);
                i_data_3 <= std_logic_vector(unsigned(i_data_3) + 1);
            else
                i_valid <= '0';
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
    begin
        test_runner_setup(runner, runner_cfg);
        wait_clock(s_axi_aclk, 10);
        s_axi_aresetn <= '1';
        axi_init;
        if run("auto") then
            info("Hello world!");
            -----------------------------
            -- 1. READ MAGIC -> 0x52585431
            -----------------------------
            axi_read(x"00");
            check(
            s_axi_rdata = x"52585431",
            "Mismatch! Actual=" &
            to_hstring(s_axi_rdata) &
            " vs Expected=0x52585431"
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
            axi_read(x"10");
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
                wait until rising_edge(i_valid);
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
            wait until o_valid = '1' for C_TIMEOUT;
            v_integer := to_integer(unsigned(o_data_0));
            for i in 0 to 9 loop
                wait until rising_edge(i_valid);
            end loop;
            check(
            unsigned(o_data_0) = v_integer,
            "Mismatch! Actual=" &
            integer'image(to_integer(unsigned(o_data_0))) &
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
        end if;
        test_runner_cleanup(runner);
    end process main;
    -- ==========================================================================
end;