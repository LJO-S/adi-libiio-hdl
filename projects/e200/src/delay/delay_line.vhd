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
        i_data_tag   : in std_logic_vector(1 downto 0);
        i_data_valid : in std_logic;
        -- Output data
        o_data_re    : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_data_im    : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_data_tag   : out std_logic_vector(1 downto 0);
        o_data_valid : out std_logic
    );
end entity delay_line;

architecture rtl of delay_line is
    -- Storage is rounded up to a power of two so every i_delay value in
    -- [0, 2**C_ADDR_BITS) is an in-range index. The port is C_ADDR_BITS wide and
    -- i_delay is host-driven (DECHIRP_DLY over AXI in fmcw_core); an out-of-range
    -- write must not alias to a wrong tap or run off the array bound. G_MAX_DELAY
    -- is therefore a "provide at least this much delay" floor.
    constant C_ADDR_BITS : integer := integer(ceil(log2(real(G_MAX_DELAY))));
    constant C_DEPTH     : integer := 2 ** C_ADDR_BITS;
    -- Type
    type t_delay_line is array (0 to C_DEPTH - 1) of std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    type t_delay_line_tag is array (0 to C_DEPTH - 1) of std_logic_vector(1 downto 0);
    -- Signals
    signal r_delay               : unsigned(C_ADDR_BITS - 1 downto 0)     := (others => '0');
    signal r_data_re_delay_line  : t_delay_line                           := (others => (others => '0'));
    signal r_data_im_delay_line  : t_delay_line                           := (others => (others => '0'));
    signal r_data_tag_delay_line : t_delay_line_tag                       := (others => (others => '0'));
    signal r_valid_delay_line    : std_logic_vector(C_DEPTH - 1 downto 0) := (others => '0');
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
                r_data_re_delay_line  <= i_data_re & r_data_re_delay_line(r_data_re_delay_line'low to r_data_re_delay_line'high - 1);
                r_data_im_delay_line  <= i_data_im & r_data_im_delay_line(r_data_im_delay_line'low to r_data_im_delay_line'high - 1);
                r_data_tag_delay_line <= i_data_tag & r_data_tag_delay_line(r_data_tag_delay_line'low to r_data_tag_delay_line'high - 1);
                r_valid_delay_line    <= r_valid_delay_line(r_valid_delay_line'high - 1 downto r_valid_delay_line'low) & '1';
                -- Output mux
                o_data_re    <= r_data_re_delay_line(to_integer(r_delay));
                o_data_im    <= r_data_im_delay_line(to_integer(r_delay));
                o_data_tag   <= r_data_tag_delay_line(to_integer(r_delay));
                o_data_valid <= r_valid_delay_line(to_integer(r_delay));
            end if;
        end if;
    end process p_delay_line;
    -- ==========================================================================
end architecture;