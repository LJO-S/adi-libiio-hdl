library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity rx_tap is
    generic (
        G_DATA_WIDTH : natural := 16
    );
    port (
        l_clk : in std_logic; -- axi_ad9361 l_clk
        --------------------------
        -- AXI4 Lite interface
        --------------------------
        s_axi_aclk    : in std_logic;
        s_axi_aresetn : in std_logic;
        -- RADDR
        s_axi_araddr  : in std_logic_vector(7 downto 0);
        s_axi_arprot  : in std_logic_vector(2 downto 0); -- IGNORED
        s_axi_arvalid : in std_logic;
        s_axi_arready : out std_logic;
        -- RDATA
        s_axi_rdata  : out std_logic_vector(31 downto 0);
        s_axi_rvalid : out std_logic;
        s_axi_rresp  : out std_logic_vector(1 downto 0);
        s_axi_rready : in std_logic;
        -- WADDR
        s_axi_awaddr  : in std_logic_vector(7 downto 0);
        s_axi_awprot  : in std_logic_vector(2 downto 0); -- IGNORED
        s_axi_awvalid : in std_logic;
        s_axi_awready : out std_logic;
        -- WDATA
        s_axi_wdata  : in std_logic_vector(31 downto 0);
        s_axi_wstrb  : in std_logic_vector(3 downto 0); -- IGNORED
        s_axi_wvalid : in std_logic;
        s_axi_wready : out std_logic;
        -- WRESP
        s_axi_bresp  : out std_logic_vector(1 downto 0);
        s_axi_bvalid : out std_logic;
        s_axi_bready : in std_logic;
        --------------------------
        -- The rest?
        --------------------------
        -- Input 
        -- (RX I/Q from rx_fir_decimator)
        i_valid    : in std_logic;
        i_data_0   : in std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        i_data_1   : in std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        i_enable_0 : in std_logic;
        i_enable_1 : in std_logic;

        -- (RX I/Q from axi_ad9361)
        i_data_2   : in std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        i_data_3   : in std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        i_enable_2 : in std_logic;
        i_enable_3 : in std_logic;

        -- Output
        -- To util_cpack
        o_valid    : out std_logic;
        o_data_0   : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_data_1   : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_data_2   : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_data_3   : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_enable_0 : out std_logic;
        o_enable_1 : out std_logic;
        o_enable_2 : out std_logic;
        o_enable_3 : out std_logic
    );
end entity rx_tap;

architecture rtl of rx_tap is
    -- Constants
    constant C_MAGIC : std_logic_vector(31 downto 0) := x"52585431"; -- ascii RXT1
    -------------
    -- Types
    -------------
    -------------
    -- Signals
    -------------
    signal r_arready           : std_logic                           := '0';
    signal r_rvalid            : std_logic                           := '0';
    signal r_rready            : std_logic                           := '0';
    signal r_awready_wready    : std_logic                           := '0';
    signal r_bvalid            : std_logic                           := '0';
    signal r_ctrl              : std_logic_vector(31 downto 0)       := (others => '0');
    signal r_spare             : std_logic_vector(31 downto 0)       := (others => '0');
    signal r_counter_a         : unsigned(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal r_counter_gray_a    : unsigned(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal r_counter_gray_meta : unsigned(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal r_counter_gray_b    : unsigned(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal r_counter_b         : unsigned(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    -- CDC
    signal r_ramp_en_meta, r_ramp_en : std_logic := '0';

    -------------
    -- Attributes
    -------------
    attribute ASYNC_REG                                     : string;
    attribute ASYNC_REG of r_ramp_en_meta, r_ramp_en        : signal is "TRUE";
    attribute ASYNC_REG of r_counter_gray_meta, r_counter_b : signal is "TRUE";
    -- -------------
    -- Functions
    -- -------------
    function f_bin2gray (
        binary : unsigned
    ) return unsigned is
        variable v_gray : unsigned(binary'range) := (others => '0');
    begin
        v_gray(v_gray'high) := binary(binary'high);
        for i in binary'high - 1 downto binary'low loop
            v_gray(i) := binary(i + 1) xor binary(i);
        end loop;
        return v_gray;
    end function;

    function f_gray2bin (
        gray : unsigned
    ) return unsigned is
        variable v_binary : unsigned(gray'range) := (others => '0');
    begin
        v_binary(v_binary'high) := gray(gray'high);
        for i in gray'high - 1 downto gray'low loop
            v_binary(i) := v_binary(i + 1) xor gray(i);
        end loop;
        return v_binary;
    end function;
begin
    -- ==========================================================================
    -- Combinatorial

    -- Axi connections
    s_axi_rvalid  <= r_rvalid;
    s_axi_arready <= r_arready;
    s_axi_awready <= r_awready_wready;
    s_axi_wready  <= r_awready_wready;
    s_axi_bvalid  <= r_bvalid;
    -- Gray
    r_counter_gray_a <= f_bin2gray(r_counter_a);
    r_counter_b      <= f_gray2bin(r_counter_gray_b);
    -- ==========================================================================
    p_axi_read : process (s_axi_aclk, s_axi_aresetn)
    begin
        if (s_axi_aresetn = '0') then
            r_arready   <= '0';
            r_rvalid    <= '0';
            r_rready    <= '0';
            s_axi_rdata <= (others => '0');
            s_axi_rresp <= (others => '0');
        elsif rising_edge(s_axi_aclk) then
            ------------------
            -- RADDR / RDATA
            ------------------
            if (s_axi_rready = '1') and (r_rvalid = '1') then
                r_rvalid <= '0';
            end if;

            r_arready <= (s_axi_arvalid) and not r_arready;
            if (r_arready = '1') then
                r_rvalid <= '1';
                case s_axi_araddr is
                    when x"00" =>
                        s_axi_rdata <= C_MAGIC;
                    when x"04" =>
                        s_axi_rdata <= r_ctrl;
                    when x"08" =>
                        s_axi_rdata <= r_spare;
                    when x"0C" =>
                        s_axi_rdata <= std_logic_vector(resize(unsigned(r_counter_b), s_axi_rdata'length));
                    when others =>
                        null;
                end case;
            end if;

            -----------
            -- RRESP
            -----------
            s_axi_rresp <= (others => '0'); -- always OK (00) 

        end if;
    end process p_axi_read;

    p_axi_write : process (s_axi_aclk, s_axi_aresetn)
    begin
        if (s_axi_aresetn = '0') then
            r_awready_wready <= '0';
            r_bvalid         <= '0';
            r_ctrl           <= (others => '0');
            r_spare          <= (others => '0');
            s_axi_bresp      <= (others => '0');
        elsif rising_edge(s_axi_aclk) then
            ------------------
            -- WADDR / WDATA
            ------------------
            if (s_axi_bready = '1') and (r_bvalid = '1') then
                r_bvalid <= '0';
            end if;

            r_awready_wready <= s_axi_awvalid and s_axi_wvalid and not r_awready_wready;
            if (r_awready_wready = '1') then
                r_bvalid <= '1';
                case s_axi_awaddr is
                    when x"04" =>
                        r_ctrl <= s_axi_wdata;
                    when x"08" =>
                        r_spare <= s_axi_wdata;
                    when others =>
                        null;
                end case;
            end if;
            ---------------
            -- BRESP
            ---------------
            s_axi_bresp <= (others => '0');

        end if;
    end process p_axi_write;
    -- ==========================================================================
    -- s_axi_aclk -> l_clk
    p_cdc_a : process (l_clk)
    begin
        if rising_edge(l_clk) then
            r_ramp_en_meta <= r_ctrl(0);
            r_ramp_en      <= r_ramp_en_meta;
        end if;
    end process p_cdc_a;
    -- ==========================================================================
    -- l_clk -> s_axi_aclk 
    p_cdc_b : process (l_clk)
    begin
        if rising_edge(l_clk) then
            r_counter_gray_meta <= r_counter_gray_a;
            r_counter_gray_b    <= r_counter_gray_meta;
        end if;
    end process p_cdc_b;
    -- ==========================================================================
    p_main : process (l_clk)
    begin
        if rising_edge(l_clk) then
            o_valid    <= i_valid;
            o_data_1   <= i_data_1;
            o_data_2   <= i_data_2;
            o_data_3   <= i_data_3;
            o_enable_0 <= i_enable_0;
            o_enable_1 <= i_enable_1;
            o_enable_2 <= i_enable_2;
            o_enable_3 <= i_enable_3;

            if (r_ramp_en /= '1') then
                o_data_0 <= i_data_0;
            else
                o_data_0 <= std_logic_vector(r_counter_a);
                if (i_valid = '1') then
                    r_counter_a <= r_counter_a + 1;
                end if;
            end if;
        end if;
    end process p_main;
end architecture;