library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
-- 
use std.textio.all;
-- 
entity halfband_decimate_stage is
    generic (
        G_DATA_WIDTH     : natural := 16;
        G_COEFF_WIDTH    : natural := 16;
        G_NUM_TAPS_UPPER : natural := 14;
        G_NUM_TAPS_LOWER : natural := 6;
        G_INIT_FILE      : string  := "/mnt/tools/projects/sdr/antsdr/antsdr-fmcw-radar/firmware/plutosdr-fw/hdl/projects/e200/src/decimate/HBF_16_2.txt"
    );
    port (
        clk : in std_logic;
        -- Input
        i_tag   : in std_logic_vector(1 downto 0);
        i_data  : in std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        i_valid : in std_logic;
        -- Output
        o_tag   : out std_logic_vector(1 downto 0);
        o_data  : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_valid : out std_logic
    );
end entity halfband_decimate_stage;

architecture rtl of halfband_decimate_stage is
    --------------------
    -- Constants
    --------------------
    constant C_COEFF_FRAC_WIDTH : natural                           := G_COEFF_WIDTH - 1;
    constant C_BIT_GROWTH       : natural                           := integer(ceil(log2(real(G_NUM_TAPS_UPPER))));
    constant C_CLIP_MAX_SIGNED  : signed(G_DATA_WIDTH - 1 downto 0) := (G_DATA_WIDTH - 1 => '0', others => '1');
    constant C_CLIP_MIN_SIGNED  : signed(G_DATA_WIDTH - 1 downto 0) := (G_DATA_WIDTH - 1 => '1', others => '0');
    --------------------
    -- Types
    --------------------
    type t_array_slv is array (natural range <>) of std_logic_vector;
    type t_array_of_array_slv is array (natural range <>) of t_array_slv;
    --------------------
    -- Functions
    --------------------
    -- The following code either initializes the memory values to a specified file or to all zeros to match hardware
    impure function init_ram_from_file return t_array_slv is
        file v_read_file : text open read_mode is G_INIT_FILE;
        variable v_line  : line;
        variable v_slv   : std_logic_vector(G_COEFF_WIDTH - 1 downto 0);
        variable v_ram   : t_array_slv(0 to (G_NUM_TAPS_UPPER/2) - 1)(G_COEFF_WIDTH - 1 downto 0);
        variable v_idx   : natural := 0;
    begin
        v_idx := 0;
        for i in 0 to (G_NUM_TAPS_UPPER/2) - 1 loop
            readline(v_read_file, v_line);
            read(v_line, v_slv);
            v_ram(v_idx) := v_slv;
            v_idx        := v_idx + 1;
        end loop;
        return v_ram;
    end function;
    --------------------
    -- Signals
    --------------------
    signal coefficient_memory                       : t_array_slv(0 to (G_NUM_TAPS_UPPER/2) - 1)(G_COEFF_WIDTH - 1 downto 0)                           := init_ram_from_file;
    signal r_data_upper                             : std_logic_vector(G_DATA_WIDTH - 1 downto 0)                                                      := (others => '0');
    signal r_data_lower                             : std_logic_vector(G_DATA_WIDTH - 1 downto 0)                                                      := (others => '0');
    signal r_sel                                    : std_logic                                                                                        := '0';
    signal r_valid                                  : std_logic                                                                                        := '0';
    signal r_prod                                   : t_array_slv(0 to (G_NUM_TAPS_UPPER/2) - 1)(G_DATA_WIDTH + G_COEFF_WIDTH - 1 downto 0)            := (others => (others => '0'));
    signal r_valid_d1                               : std_logic                                                                                        := '0';
    signal r_tag_d1                                 : std_logic_vector(1 downto 0)                                                                     := (others => '0');
    signal r_delay_line_upper                       : t_array_slv(0 to G_NUM_TAPS_UPPER - 1)(G_DATA_WIDTH + G_COEFF_WIDTH + C_BIT_GROWTH - 1 downto 0) := (others => (others => '0'));
    signal r_delay_line_lower                       : t_array_slv(0 to G_NUM_TAPS_LOWER)(G_DATA_WIDTH - 1 downto 0)                                    := (others => (others => '0'));
    signal r_dlyline_valid                          : std_logic                                                                                        := '0';
    signal r_dlyline_tag                            : std_logic_vector(1 downto 0)                                                                     := (others => '0');
    signal r_acc_upper                              : std_logic_vector(G_DATA_WIDTH + G_COEFF_WIDTH + C_BIT_GROWTH - 1 downto 0)                       := (others => '0');
    signal r_acc_lower                              : std_logic_vector(G_DATA_WIDTH - 1 downto 0)                                                      := (others => '0');
    signal r_acc_shifted                            : signed(G_DATA_WIDTH + C_BIT_GROWTH downto 0)                                                     := (others => '0');
    signal r_postproc_valid                         : std_logic                                                                                        := '0';
    signal r_postproc_valid_d1, r_postproc_valid_d2 : std_logic                                                                                        := '0';
    signal r_acc_clip                               : std_logic_vector(G_DATA_WIDTH - 1 downto 0)                                                      := (others => '0');
    signal r_tag                                    : std_logic_vector(1 downto 0)                                                                     := (others => '0');
    signal r_tag_pending                            : std_logic_vector(1 downto 0)                                                                     := (others => '0');
    signal r_postproc_tag                           : std_logic_vector(1 downto 0)                                                                     := (others => '0');
    signal r_postproc_tag_d1, r_postproc_tag_d2     : std_logic_vector(1 downto 0)                                                                     := (others => '0');

    -- Chain adds in fabric: a DSP48 has no product output, so absorbing them duplicates every shared multiplier.
    attribute use_dsp                       : string;
    attribute use_dsp of r_delay_line_upper : signal is "no";
begin
    -- ================================================================
    -- Combinatorial r_data_lower_d2
    o_data  <= r_acc_clip;
    o_valid <= r_postproc_valid_d2;
    o_tag   <= r_postproc_tag_d2;
    -- ================================================================
    p_register_input : process (clk)
    begin
        if rising_edge(clk) then
            r_valid <= '0';
            if (i_valid = '1') then
                if (i_tag(0) = '1') then
                    -- restart: this sample is vetoed, next one is forced onto "upper"
                    r_sel         <= '1';
                    r_data_lower  <= i_data;
                    r_tag_pending <= i_tag;
                else
                    r_sel <= not(r_sel);
                    if (r_sel = '1') then
                        r_data_upper  <= i_data;
                        r_valid       <= '1';
                        r_tag         <= r_tag_pending;
                        r_tag_pending <= (others => '0');
                    else
                        r_data_lower <= i_data;
                    end if;
                end if;
            end if;
        end if;
    end process p_register_input;
    -- ================================================================
    p_mac_and_delay_line_upper : process (clk)
        variable v_result : signed(G_DATA_WIDTH + G_COEFF_WIDTH - 1 downto 0) := (others => '0');
    begin
        if rising_edge(clk) then
            -- Note: this implements a Transposed filter
            if (r_valid = '1') then
                ------------------
                -- Multiply, one per symmetric pair
                ------------------
                for tap in 0 to (G_NUM_TAPS_UPPER/2) - 1 loop
                    r_prod(tap) <= std_logic_vector(signed(coefficient_memory(tap)) * signed(r_data_upper));
                end loop;
                -- LOWER stays on r_valid, since the next input overwrites r_data_lower. PIPE 0 now reads it two
                -- clocks after the shift, which is safe: r_valid never fires on consecutive clocks.
                r_delay_line_lower <= r_data_lower & r_delay_line_lower(r_delay_line_lower'low to r_delay_line_lower'high - 1);
            end if;
            r_valid_d1 <= r_valid;
            r_tag_d1   <= r_tag;
            if (r_valid_d1 = '1') then
                ------------------
                -- Accumulate delay line, each product feeding two taps
                ------------------
                for tap in 0 to (G_NUM_TAPS_UPPER/2) - 1 loop
                    v_result := signed(r_prod(tap));
                    if (tap = 0) then
                        r_delay_line_upper(tap)                     <= std_logic_vector(resize(v_result, r_delay_line_upper(0)'length));
                        r_delay_line_upper(r_delay_line_upper'high) <= std_logic_vector(resize(signed(r_delay_line_upper(r_delay_line_upper'high - 1)) + v_result, r_delay_line_upper(0)'length));
                    else
                        r_delay_line_upper(tap)                           <= std_logic_vector(resize(signed(r_delay_line_upper(tap - 1)) + v_result, r_delay_line_upper(0)'length));
                        r_delay_line_upper(r_delay_line_upper'high - tap) <= std_logic_vector(resize(signed(r_delay_line_upper(r_delay_line_upper'high - tap - 1)) + v_result, r_delay_line_upper(0)'length));
                    end if;
                end loop;
            end if;
            r_dlyline_valid <= r_valid_d1;
            r_dlyline_tag   <= r_tag_d1;
        end if;
    end process p_mac_and_delay_line_upper;
    -- ================================================================
    p_saturate_and_ovf : process (clk)
    begin
        if rising_edge(clk) then
            ------------------
            -- PIPE 0
            -- Fetch value
            ------------------
            r_acc_upper      <= r_delay_line_upper(r_delay_line_upper'high);
            r_acc_lower      <= r_delay_line_lower(r_delay_line_lower'high);
            r_postproc_valid <= r_dlyline_valid;
            r_postproc_tag   <= r_dlyline_tag;
            ------------------
            -- PIPE 1
            -- Add & Scale
            ------------------
            -- Shift right by 1 implements the implicit 0.5 coefficient for the lower branch
            r_acc_shifted <= resize(
                shift_right(signed(r_acc_upper), C_COEFF_FRAC_WIDTH) + shift_right(signed(r_acc_lower), 1),
                r_acc_shifted'length
                );
            r_postproc_valid_d1 <= r_postproc_valid;
            r_postproc_tag_d1   <= r_postproc_tag;
            ------------------
            -- PIPE 2
            -- Clip
            ------------------
            if (r_acc_shifted > C_CLIP_MAX_SIGNED) then
                r_acc_clip <= std_logic_vector(C_CLIP_MAX_SIGNED);
            elsif (r_acc_shifted < C_CLIP_MIN_SIGNED) then
                r_acc_clip <= std_logic_vector(C_CLIP_MIN_SIGNED);
            else
                r_acc_clip <= std_logic_vector(resize(r_acc_shifted, G_DATA_WIDTH));
            end if;
            r_postproc_valid_d2 <= r_postproc_valid_d1;
            r_postproc_tag_d2   <= r_postproc_tag_d1;
        end if;
    end process p_saturate_and_ovf;
    -- ================================================================
end architecture;