---------------------------------------------------------------------------
-- Title       : Chirp Generator 
-- Design      : chirp_generator
-- Description : Tracks number of samples emitted by DDS and accepts new wave configurations
--               between periods.
---------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity chirp_generator is
    generic (
        G_DATA_WIDTH : natural := 16;
        G_INIT_FILE  : string
    );
    port (
        l_clk  : in std_logic;
        enable : in std_logic;
        -- Configuration
        i_cfg_ftw_start   : in std_logic_vector(31 downto 0);
        i_cfg_ftw_slope   : in std_logic_vector(31 downto 0);
        i_cfg_chirp_len   : in std_logic_vector(31 downto 0);
        i_cfg_triangle_en : in std_logic;
        i_cfg_tdm_en      : in std_logic;
        i_cfg_valid       : in std_logic;
        o_cfg_ready       : out std_logic;
        -- New sample request
        i_new_sample_request : in std_logic;
        -- Output
        o_data_re          : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_data_im          : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_data_valid       : out std_logic;
        o_data_new_leg     : out std_logic;
        o_data_new_period  : out std_logic;
        o_data_antenna_sel : out std_logic
    );
end entity chirp_generator;

architecture rtl of chirp_generator is
    signal r_cfg_ready                                  : std_logic                     := '0';
    signal r_chirp_sample_cnt                           : unsigned(31 downto 0)         := (others => '0');
    signal r_cfg_ftw_start_pending, r_cfg_ftw_start     : std_logic_vector(31 downto 0) := (others => '0');
    signal r_cfg_ftw_slope_pending, r_cfg_ftw_slope     : std_logic_vector(31 downto 0) := (others => '0');
    signal r_cfg_chirp_len_pending, r_cfg_chirp_len     : std_logic_vector(31 downto 0) := (others => '0');
    signal r_cfg_triangle_en_pending, r_cfg_triangle_en : std_logic                     := '0';
    signal r_cfg_tdm_en_pending, r_cfg_tdm_en           : std_logic                     := '0';
    signal r_cfg_reset                                  : std_logic                     := '0';
    signal r_cfg_leg_reset                              : std_logic                     := '0';
    signal r_cfg_ftw_hold                               : std_logic                     := '0';
    signal r_down                                       : std_logic                     := '0';
    signal r_antenna_sel                                : std_logic                     := '0';
begin
    -- ==========================================================================
    o_cfg_ready <= r_cfg_ready;
    -- ==========================================================================
    p_configuration : process (l_clk)
    begin
        if rising_edge(l_clk) then
            -- Process handles the config handshake. Needs to be able to handle
            -- always on and strobed (with arbitrary idle time) 'data_request' from Tx src_mux

            -- Ready backpressure
            r_cfg_ready <= '0';
            if (i_cfg_valid = '1') and (r_cfg_ready = '0') and ((r_chirp_sample_cnt >= unsigned(r_cfg_chirp_len) - 2) or (enable = '0')) then
                r_cfg_ready <= '1';
            end if;

            -- Latch into shadow registers until next period
            if (i_cfg_valid = '1') and (r_cfg_ready = '1') then
                r_cfg_ftw_start_pending   <= i_cfg_ftw_start;
                r_cfg_ftw_slope_pending   <= i_cfg_ftw_slope;
                r_cfg_chirp_len_pending   <= i_cfg_chirp_len;
                r_cfg_triangle_en_pending <= i_cfg_triangle_en;
                r_cfg_tdm_en_pending      <= i_cfg_tdm_en;
            end if;
        end if;
    end process p_configuration;
    -- ==========================================================================
    p_main : process (l_clk)
    begin
        if rising_edge(l_clk) then
            -----------------------------------------
            -- Sample count
            if (enable = '1') then
                if (i_new_sample_request = '1') then
                    r_cfg_reset        <= '0';
                    r_cfg_leg_reset    <= '0';
                    r_cfg_ftw_hold     <= '0';
                    r_chirp_sample_cnt <= r_chirp_sample_cnt + 1;
                    if (r_chirp_sample_cnt >= unsigned(r_cfg_chirp_len) - 1) then
                        r_chirp_sample_cnt <= (others => '0');
                        if (r_cfg_triangle_en = '1') and (r_down = '0') then
                            r_down          <= '1';
                            r_cfg_ftw_slope <= std_logic_vector(0 - unsigned(r_cfg_ftw_slope));
                            r_cfg_ftw_hold  <= '1';
                        elsif (r_cfg_tdm_en = '1') and (r_antenna_sel = '0') then
                            r_antenna_sel   <= '1';
                            r_down          <= '0';
                            r_cfg_leg_reset <= '1';
                            if (r_cfg_triangle_en = '1') then
                                r_cfg_ftw_slope <= std_logic_vector(0 - unsigned(r_cfg_ftw_slope)); -- back to up
                            end if;
                        else
                            r_cfg_ftw_start   <= r_cfg_ftw_start_pending;
                            r_cfg_ftw_slope   <= r_cfg_ftw_slope_pending;
                            r_cfg_chirp_len   <= r_cfg_chirp_len_pending;
                            r_cfg_triangle_en <= r_cfg_triangle_en_pending;
                            r_cfg_tdm_en      <= r_cfg_tdm_en_pending;
                            r_down            <= '0';
                            r_antenna_sel     <= '0';
                            r_cfg_reset       <= '1';
                        end if;
                    end if;
                end if;
            else
                r_chirp_sample_cnt  <= (others => '0');
                r_cfg_ftw_start     <= r_cfg_ftw_start_pending;
                r_cfg_ftw_slope     <= r_cfg_ftw_slope_pending;
                r_cfg_chirp_len     <= r_cfg_chirp_len_pending;
                r_cfg_triangle_en   <= r_cfg_triangle_en_pending;
                r_cfg_tdm_en        <= r_cfg_tdm_en_pending;
                r_down              <= '0';
                r_antenna_sel       <= '0';
                r_cfg_reset         <= '1';
                r_cfg_leg_reset     <= '0';
            end if;
            -----------------------------------------
        end if;
    end process p_main;
    -- ==========================================================================
    chirp_dds_inst : entity work.chirp_dds
        generic map(
            G_DATA_WIDTH => G_DATA_WIDTH,
            G_INIT_FILE  => G_INIT_FILE
        )
        port map
        (
            clk               => l_clk,
            enable            => enable,
            i_cfg_ftw_start   => r_cfg_ftw_start,
            i_cfg_ftw_incr    => r_cfg_ftw_slope,
            i_cfg_ftw_hold    => r_cfg_ftw_hold,
            i_cfg_reset       => r_cfg_reset,
            i_cfg_leg_reset   => r_cfg_leg_reset,
            i_cfg_antenna_sel => r_antenna_sel,
            i_valid           => i_new_sample_request,
            o_data_i          => o_data_re,
            o_data_q          => o_data_im,
            o_valid           => o_data_valid,
            o_new_leg         => o_data_new_leg,
            o_new_period      => o_data_new_period,
            o_antenna_sel     => o_data_antenna_sel
        );
    -- ==========================================================================
end architecture;