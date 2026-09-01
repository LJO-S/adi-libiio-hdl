library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity delay_line is
    generic (
        G_DATA_WIDTH : integer := 16;
        G_MAX_DELAY  : integer := 256
    );
    port (
        clk   : in std_logic;
        reset : in std_logic;
        -- Control
        i_delay       : in std_logic_vector(integer(ceil(log2(real(G_MAX_DELAY)))) - 1 downto 0); -- 0 - G_MAX_DELAY-1 samples
        i_delay_valid : in std_logic;
        -- Input data
        i_data_re    : in std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        i_data_im    : in std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        i_data_valid : in std_logic;
        -- Output data
        o_data_re    : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_data_im    : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_data_valid : out std_logic
    );
end entity delay_line;

architecture rtl of delay_line is
    -- Constants
    -- Type
    type t_delay_line is array (0 to G_MAX_DELAY - 1) of std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    -- Signals
    signal r_delay              : unsigned(integer(ceil(log2(real(G_MAX_DELAY)))) - 1 downto 0) := (others => '0');
    signal r_data_re_delay_line : t_delay_line                                                  := (others => (others => '0'));
    signal r_data_im_delay_line : t_delay_line                                                  := (others => (others => '0'));
    signal r_valid_delay_line   : std_logic_vector(G_MAX_DELAY - 1 downto 0)                    := (others => '0');
begin
    -- ==========================================================================
    p_delay_line : process (clk)
    begin
        if rising_edge(clk) then
            if (i_delay_valid = '1') then
                r_delay <= unsigned(i_delay);
            end if;
            if (i_data_valid = '1') then
                -- Shift registers
                r_data_re_delay_line <= i_data_re & r_data_re_delay_line(r_data_re_delay_line'low to r_data_re_delay_line'high - 1);
                r_data_im_delay_line <= i_data_im & r_data_im_delay_line(r_data_im_delay_line'low to r_data_im_delay_line'high - 1);
                r_valid_delay_line   <= r_valid_delay_line(r_valid_delay_line'high - 1 downto r_valid_delay_line'low) & '1';
                -- Output mux
                o_data_re    <= r_data_re_delay_line(to_integer(r_delay));
                o_data_im    <= r_data_im_delay_line(to_integer(r_delay));
                o_data_valid <= r_valid_delay_line(to_integer(r_delay));
            end if;
        end if;
    end process p_delay_line;
    -- ==========================================================================
end architecture;