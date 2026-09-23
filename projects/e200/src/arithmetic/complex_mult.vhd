-- ====================================================================
-- Performs complex multiplication.
-- Latency: 5 cc from the inputs to o_pr/o_pi (PIPE0 input register, then
-- the add -> mult -> add chain in p_common/p_real/p_imag; o_pr/o_pi are a
-- concurrent read of the final r_pr/r_pi register). 
-- ====================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity complex_mult is
    generic (
        G_WIDTH_A : positive := 16;
        G_WIDTH_B : positive := 16
    );
    port (
        clk : in std_logic;
        -- Term A
        i_ar : in std_logic_vector(G_WIDTH_A - 1 downto 0);
        i_ai : in std_logic_vector(G_WIDTH_A - 1 downto 0);
        -- Term B
        i_br : in std_logic_vector(G_WIDTH_B - 1 downto 0);
        i_bi : in std_logic_vector(G_WIDTH_B - 1 downto 0);
        -- Control
        i_valid : in std_logic;
        -- Output
        o_pr : out std_logic_vector(G_WIDTH_A + G_WIDTH_B downto 0);
        o_pi : out std_logic_vector(G_WIDTH_A + G_WIDTH_B downto 0)
    );
end entity complex_mult;

architecture rtl of complex_mult is

    signal r_ar    : signed(G_WIDTH_A - 1 downto 0) := (others => '0');
    signal r_ar_d1 : signed(G_WIDTH_A - 1 downto 0) := (others => '0');
    signal r_ar_d2 : signed(G_WIDTH_A - 1 downto 0) := (others => '0');

    signal r_ai    : signed(G_WIDTH_A - 1 downto 0) := (others => '0');
    signal r_ai_d1 : signed(G_WIDTH_A - 1 downto 0) := (others => '0');
    signal r_ai_d2 : signed(G_WIDTH_A - 1 downto 0) := (others => '0');

    signal r_br    : signed(G_WIDTH_B - 1 downto 0) := (others => '0');
    signal r_br_d1 : signed(G_WIDTH_B - 1 downto 0) := (others => '0');
    signal r_br_d2 : signed(G_WIDTH_B - 1 downto 0) := (others => '0');

    signal r_bi    : signed(G_WIDTH_B - 1 downto 0) := (others => '0');
    signal r_bi_d1 : signed(G_WIDTH_B - 1 downto 0) := (others => '0');
    signal r_bi_d2 : signed(G_WIDTH_B - 1 downto 0) := (others => '0');

    signal r_add_common  : signed(G_WIDTH_A downto 0)             := (others => '0');
    signal r_mult_common : signed(G_WIDTH_A + G_WIDTH_B downto 0) := (others => '0');
    signal r_common      : signed(G_WIDTH_A + G_WIDTH_B downto 0) := (others => '0');

    signal r_add_re : signed(G_WIDTH_B downto 0) := (others => '0');
    signal r_add_im : signed(G_WIDTH_B downto 0) := (others => '0');

    signal r_mult_re : signed(G_WIDTH_A + G_WIDTH_B downto 0) := (others => '0');
    signal r_mult_im : signed(G_WIDTH_A + G_WIDTH_B downto 0) := (others => '0');

    signal r_pr : signed(G_WIDTH_A + G_WIDTH_B downto 0) := (others => '0');
    signal r_pi : signed(G_WIDTH_A + G_WIDTH_B downto 0) := (others => '0');
begin
    -- ===================================================================
    -- Canonical Representation
    -- P = (Ar + j*Ai)*(Br + j*Bi)
    -- P = (ArBr - AiBi) + j(ArBi + AiBr)
    -- 
    -- This is 4 MULTs and 3 ADDs.
    -- 
    -- Pr = ArBr - AiBi = ArBr - AiBi + ArBi - ArBi
    --                  = Bi(Ar - Ai) + Ar(Br - Bi)
    --                  = C + Ar(Br - Bi)
    -- 
    -- Pi = ArBi + AiBr = ArBi + AiBr + AiBi - AiBi
    --                  = Bi(Ar - Ai) + Ai(Bi + Br)
    --                  = C + Ai(Bi + Br)
    -- 
    -- Since C=Bi(Ar-Ai) can be re-used, the equation is now down to 3 MULTs and 5 ADDs 
    -- 
    -- ===================================================================
    p_pipeline : process (clk)
    begin
        if rising_edge(clk) then
            -- PIPE 0
            if (i_valid = '1') then
                r_ar <= signed(i_ar);
                r_ai <= signed(i_ai);
                r_br <= signed(i_br);
                r_bi <= signed(i_bi);
            end if;
            -- PIPE 1
            r_ar_d1 <= r_ar;
            r_ai_d1 <= r_ai;
            r_br_d1 <= r_br;
            r_bi_d1 <= r_bi;
            -- PIPE 2
            r_ar_d2 <= r_ar_d1;
            r_ai_d2 <= r_ai_d1;
            r_br_d2 <= r_br_d1;
            r_bi_d2 <= r_bi_d1;

        end if;
    end process p_pipeline;
    -- ===================================================================
    p_common : process (clk)
    begin
        if rising_edge(clk) then
            r_add_common  <= RESIZE(r_ar, G_WIDTH_A + 1) - RESIZE(r_ai, G_WIDTH_A + 1);
            r_mult_common <= r_add_common * r_bi_d1;
            r_common      <= r_mult_common;
        end if;
    end process p_common;
    -- ===================================================================
    p_real : process (clk)
    begin
        if rising_edge(clk) then
            r_add_re  <= resize(r_br_d1, G_WIDTH_B + 1) - resize(r_bi_d1, G_WIDTH_B + 1);
            r_mult_re <= r_ar_d2 * r_add_re;
            r_pr      <= r_mult_re + r_common;
        end if;
    end process p_real;
    -- ===================================================================
    p_imag : process (clk)
    begin
        if rising_edge(clk) then
            r_add_im  <= resize(r_bi_d1, G_WIDTH_B + 1) + resize(r_br_d1, G_WIDTH_B + 1);
            r_mult_im <= r_ai_d2 * r_add_im;
            r_pi      <= r_mult_im + r_common;
        end if;
    end process p_imag;
    -- ===================================================================
    -- Output
    o_pr <= std_logic_vector(r_pr);
    o_pi <= std_logic_vector(r_pi);
    -- ===================================================================
end architecture;
