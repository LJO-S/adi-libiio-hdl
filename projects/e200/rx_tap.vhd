library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity rx_tap is
    generic (
        G_DATA_WIDTH : natural := 16;
        G_RAMP_EN    : integer := 0
    );
    port (
        clk   : in std_logic; -- axi_ad9361 l_clk
        reset : in std_logic;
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
    signal r_ramp : unsigned(G_DATA_WIDTH - 1 downto 0) := (others => '0');
begin
    p_main : process (clk)
    begin
        if rising_edge(clk) then
            o_valid    <= i_valid;
            o_data_1   <= i_data_1;
            o_data_2   <= i_data_2;
            o_data_3   <= i_data_3;
            o_enable_0 <= i_enable_0;
            o_enable_1 <= i_enable_1;
            o_enable_2 <= i_enable_2;
            o_enable_3 <= i_enable_3;

            if (G_RAMP_EN = 0) then
                o_data_0 <= i_data_0;
            else
                o_data_0 <= std_logic_vector(r_ramp);
                if (i_valid = '1') then
                    r_ramp <= r_ramp + 1;
                end if;
            end if;
        end if;
    end process p_main;
end architecture;