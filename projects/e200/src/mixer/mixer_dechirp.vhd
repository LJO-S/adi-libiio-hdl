-- TODO add description of the file and the entity
-- 
-- Name: mixer_dechirp.vhd
-- Description: De-chirp mixing for FMCW radar applications
-- Notes: Valid pipeline depth = complex_mult latency (5) + p_msb_cutout register (1).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity mixer_dechirp is
    generic (
        G_DATA_WIDTH : integer := 16;
        G_MAX_DELAY  : integer := 256
    );
    port (
        clk   : in std_logic;
        reset : in std_logic;
        -----------------
        -- Control
        -----------------
        i_ctrl_delay       : in std_logic_vector(integer(ceil(log2(real(G_MAX_DELAY)))) - 1 downto 0);
        i_ctrl_delay_valid : in std_logic;
        -----------------
        -- Input data
        -----------------
        -- Tx
        i_tx_data_re    : in std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        i_tx_data_im    : in std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        i_tx_data_tag   : in std_logic_vector(1 downto 0);
        i_tx_data_valid : in std_logic;
        -- Rx
        i_rx_data_re    : in std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        i_rx_data_im    : in std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        i_rx_data_valid : in std_logic := '1';
        -----------------
        -- Output data
        -----------------
        o_if_data_re    : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_if_data_im    : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_if_data_tag   : out std_logic_vector(1 downto 0);
        o_if_data_valid : out std_logic
    );
end entity mixer_dechirp;

architecture rtl of mixer_dechirp is
    -- Constants
    -- Rx (the complex_mult B operand) is carried one bit wider than G_DATA_WIDTH
    -- so conj()'s negation of the imaginary part cannot overflow: -(-2**(N-1))
    -- needs N+1 bits. The product is therefore one bit wider too.
    constant C_RX_WIDTH : integer := G_DATA_WIDTH + 1;
    constant C_PROD_MSB : integer := G_DATA_WIDTH + C_RX_WIDTH; -- complex_mult o_p'high

    -- Signals
    signal w_dly_tx_data_re_out    : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal w_dly_tx_data_im_out    : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal w_dly_tx_data_tag_out   : std_logic_vector(1 downto 0);
    signal w_dly_tx_data_valid_out : std_logic;
    signal w_sample_valid          : std_logic;
    signal w_if_data_re_out        : std_logic_vector(C_PROD_MSB downto 0);
    signal w_if_data_im_out        : std_logic_vector(C_PROD_MSB downto 0);
    signal r_if_data_valid_out_slv : std_logic_vector(5 downto 0) := (others => '0');
    type t_delay_line_tag is array (0 to 5) of std_logic_vector(1 downto 0);
    signal r_if_data_tag_out_array : t_delay_line_tag := (others => (others => '0'));

    -- Q15 reduction: keep product bits [2*W-2 : W-1], but saturate instead of
    -- letting the slice wrap when the product does not fit int16 (a wrap in a
    -- de-chirp output is broadband spurs after the FFT).
    function q15_sat (p : std_logic_vector(C_PROD_MSB downto 0))
        return std_logic_vector is
        constant C_SMAX : signed(G_DATA_WIDTH - 1 downto 0) := to_signed(2 ** (G_DATA_WIDTH - 1) - 1, G_DATA_WIDTH);
        constant C_SMIN : signed(G_DATA_WIDTH - 1 downto 0) := to_signed(-2 ** (G_DATA_WIDTH - 1), G_DATA_WIDTH);
        variable v_shr  : signed(C_PROD_MSB - (G_DATA_WIDTH - 1) downto 0);
    begin
        v_shr := signed(p(C_PROD_MSB downto G_DATA_WIDTH - 1)); -- product >> (W-1), truncating
        if v_shr > resize(C_SMAX, v_shr'length) then
            return std_logic_vector(C_SMAX);
        elsif v_shr < resize(C_SMIN, v_shr'length) then
            return std_logic_vector(C_SMIN);
        end if;
        return std_logic_vector(resize(v_shr, G_DATA_WIDTH));
    end function q15_sat;
begin
    -- ==========================================================================
    -- Delay line to align Tx data with Rx data
    delay_line_inst : entity work.delay_line
        generic map(
            G_DATA_WIDTH => G_DATA_WIDTH,
            G_MAX_DELAY  => G_MAX_DELAY
        )
        port map
        (
            clk   => clk,
            reset => reset,
            -- Control
            i_delay       => i_ctrl_delay,
            i_delay_valid => i_ctrl_delay_valid,
            -- Input
            i_data_re    => i_tx_data_re,
            i_data_im    => i_tx_data_im,
            i_data_tag   => i_tx_data_tag,
            i_data_valid => i_tx_data_valid,
            -- Output
            o_data_re    => w_dly_tx_data_re_out,
            o_data_im    => w_dly_tx_data_im_out,
            o_data_tag   => w_dly_tx_data_tag_out,
            o_data_valid => w_dly_tx_data_valid_out
        );
    -- ==========================================================================
    -- De-chirp mixing: IF = delayed_Tx * conj(Rx).
    -- Note: Rx sign-extended to C_RX_WIDTH so -Rx_im is exact at the full-scale-negative code.
    -- Note: i_valid gates complex_mult, so it only loads on a real sample pair. This will be ruined by enabling Tx interpol or Rx decim, which will produce invalid samples. The user must gate the valid signal accordingly.
    w_sample_valid <= w_dly_tx_data_valid_out and i_rx_data_valid;
    complex_mult_inst : entity work.complex_mult
        generic map(
            G_WIDTH_A => G_DATA_WIDTH,
            G_WIDTH_B => C_RX_WIDTH
        )
        port map
        (
            clk => clk,
            -- Inputs
            i_valid => w_sample_valid,
            i_ar    => w_dly_tx_data_re_out,
            i_ai    => w_dly_tx_data_im_out,
            i_br    => std_logic_vector(resize(signed(i_rx_data_re), C_RX_WIDTH)),
            i_bi    => std_logic_vector(-resize(signed(i_rx_data_im), C_RX_WIDTH)), -- conj(Rx)
            -- Outputs
            o_pr => w_if_data_re_out,
            o_pi => w_if_data_im_out
        );
    -- ==========================================================================
    -- MSB cutout to match output data width
    p_msb_cutout : process (clk)
    begin
        if rising_edge(clk) then
            r_if_data_valid_out_slv <= r_if_data_valid_out_slv(r_if_data_valid_out_slv'high - 1 downto 0) & w_sample_valid;
            r_if_data_tag_out_array <= w_dly_tx_data_tag_out & r_if_data_tag_out_array(0 to r_if_data_tag_out_array'high - 1);
            o_if_data_re            <= q15_sat(w_if_data_re_out);
            o_if_data_im            <= q15_sat(w_if_data_im_out);
        end if;
    end process p_msb_cutout;
    o_if_data_valid <= r_if_data_valid_out_slv(r_if_data_valid_out_slv'high);
    o_if_data_tag   <= r_if_data_tag_out_array(r_if_data_tag_out_array'high) and r_if_data_valid_out_slv(r_if_data_valid_out_slv'high);
    -- ==========================================================================
end architecture;