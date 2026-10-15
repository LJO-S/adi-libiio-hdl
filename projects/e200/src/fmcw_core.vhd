library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
entity fmcw_core is
    generic (
        G_DATA_WIDTH      : natural := 16;
        G_DDS_INIT_FILE   : string;
        G_DECIM_INIT_FILE : string  := "HBF_16"; -- src/decimate/HBF_16_{0,1,2}.txt
        G_MAX_DELAY       : natural := 128;
        G_SRC_HASH        : string  := "none" -- unused: md5 of src/, keys the Vivado IP cache (system_bd.tcl)
    );
    port (
        l_clk : in std_logic; -- axi_ad9361 l_clk
        --------------------------
        -- AXI4 Lite interface
        --------------------------
        s_axi_aclk    : in std_logic;
        s_axi_aresetn : in std_logic; -- MUST COME FROM SYS_CPU_RESETN!!!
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
        -- ADC
        --------------------------
        -- Input 
        -- (RX I/Q from rx_fir_decimator)
        i_adc_valid    : in std_logic;
        i_adc_data_0   : in std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        i_adc_data_1   : in std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        i_adc_enable_0 : in std_logic;
        i_adc_enable_1 : in std_logic;

        -- (RX I/Q from axi_ad9361)
        i_adc_data_2   : in std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        i_adc_data_3   : in std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        i_adc_enable_2 : in std_logic;
        i_adc_enable_3 : in std_logic;

        -- Output
        -- To util_cpack
        o_adc_valid    : out std_logic;
        o_adc_data_0   : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_adc_data_1   : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_adc_data_2   : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_adc_data_3   : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_adc_enable_0 : out std_logic;
        o_adc_enable_1 : out std_logic;
        o_adc_enable_2 : out std_logic;
        o_adc_enable_3 : out std_logic;
        --------------------------
        -- DAC
        --------------------------
        -- from tx_fir_interpolator
        i_dac_valid_0 : in std_logic;
        i_dac_data_0  : in std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        i_dac_data_1  : in std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        -- to axi_ad9361
        o_dac_data_0 : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        o_dac_data_1 : out std_logic_vector(G_DATA_WIDTH - 1 downto 0);
        -- DMA sync mux
        i_tdd_sync : in std_logic;  -- from axi_tdd_0 (tdd_channel_1)
        o_dma_sync : out std_logic; -- to axi_ad9361_adc_dma (sync)
        -- TX switch (J30)
        o_tx_sel : out std_logic; -- TDM antenna on the DAC: 0 = A, 1 = B
        --------------------------
        -- Debug
        --------------------------
        i_dac_enable_0 : in std_logic
    );
end entity fmcw_core;

architecture rtl of fmcw_core is
    -- Constants
    constant C_MAGIC : std_logic_vector(31 downto 0) := x"464D4335"; -- ascii FMC(verno) 
    -------------
    -- Types
    -------------
    -------------
    -- Signals
    -------------
    signal r_arready                 : std_logic                     := '0';
    signal r_rvalid                  : std_logic                     := '0';
    signal r_awready_wready          : std_logic                     := '0';
    signal r_bvalid                  : std_logic                     := '0';
    signal r_ctrl                    : std_logic_vector(31 downto 0) := (others => '0');
    signal r_scratch                 : std_logic_vector(31 downto 0) := (others => '0');
    signal r_valid_counter_a         : unsigned(31 downto 0)         := (others => '0');
    signal r_valid_counter_gray_a    : unsigned(31 downto 0)         := (others => '0');
    signal r_valid_counter_gray_meta : unsigned(31 downto 0)         := (others => '0');
    signal r_valid_counter_gray_b    : unsigned(31 downto 0)         := (others => '0');
    signal r_ftw_start               : std_logic_vector(31 downto 0) := (others => '0');
    signal r_ftw_slope               : std_logic_vector(31 downto 0) := (others => '0');
    signal r_sweep_len               : std_logic_vector(31 downto 0) := (others => '0');
    signal r_dechirp_dly             : std_logic_vector(31 downto 0) := (others => '0');
    signal r_decim_sel_slv           : std_logic_vector(31 downto 0) := (others => '0');
    signal r_if_sel_slv              : std_logic_vector(31 downto 0) := (others => '0');
    signal r_commit_a                : std_logic                     := '0';
    signal r_chirp_counter           : unsigned(31 downto 0)         := (others => '0');
    signal r_chirp_counter_gray_a    : unsigned(31 downto 0)         := (others => '0');
    signal r_chirp_counter_gray_meta : unsigned(31 downto 0)         := (others => '0');
    signal r_chirp_counter_gray_b    : unsigned(31 downto 0)         := (others => '0');

    signal r_ramp_en_meta, r_ramp_en         : std_logic := '0';
    signal r_nco_en_meta, r_nco_en           : std_logic := '0';
    signal r_tx_src_meta, r_tx_src           : std_logic := '0';
    signal r_triangle_en_meta, r_triangle_en : std_logic := '0';
    signal r_rx_dbg_mux_meta, r_rx_dbg_mux   : std_logic := '0';
    signal r_sync_src_meta, r_sync_src       : std_logic := '0';
    signal r_tdm_en_meta, r_tdm_en           : std_logic := '0';
    signal r_commit_meta, r_commit_b         : std_logic := '0';
    signal r_dac_en0_meta, r_dac_en0_sync    : std_logic := '0'; -- i_dac_enable_0 into s_axi_aclk (STATUS 0x34)
    signal r_if_sel_meta, r_if_sel           : std_logic := '0';
    signal r_decim_sel_meta, r_decim_sel     : std_logic := '0';

    signal r_mux_adc_data_0 : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal r_mux_adc_data_1 : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal r_mux_adc_tag    : std_logic_vector(1 downto 0)                := (others => '0');
    signal r_mux_adc_valid  : std_logic                                   := '0';
    signal w_out_tag        : std_logic_vector(1 downto 0);
    signal r_ramp_counter   : unsigned(31 downto 0) := (others => '0');
    signal w_ramp_restart   : std_logic;
    signal w_ramp_value     : unsigned(31 downto 0);

    signal r_adc_enable_0 : std_logic                                   := '0';
    signal r_adc_enable_1 : std_logic                                   := '0';
    signal r_adc_data_2   : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal r_adc_data_3   : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal r_adc_enable_2 : std_logic                                   := '0';
    signal r_adc_enable_3 : std_logic                                   := '0';

    signal r_commit_b_d1 : std_logic := '0';
    signal w_commit_re   : std_logic := '0';

    signal r_cfg_valid                      : std_logic := '0';
    signal w_chirp_gen_data_out_re          : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal w_chirp_gen_data_out_im          : std_logic_vector(G_DATA_WIDTH - 1 downto 0);
    signal w_chirp_gen_data_out_valid       : std_logic;
    signal w_chirp_gen_data_out_new_period  : std_logic;
    signal w_chirp_gen_data_out_new_leg     : std_logic;
    signal w_chirp_gen_data_out_antenna_sel : std_logic;
    signal r_final_data_out_new_period      : std_logic := '0';
    signal w_chirp_gen_data_out_tag         : std_logic_vector(1 downto 0);
    signal w_chirp_gen_cfg_ready_out        : std_logic;

    signal w_dechirped_if_data_re_out    : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal w_dechirped_if_data_im_out    : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal w_dechirped_if_data_valid_out : std_logic                                   := '0';
    signal w_dechirped_if_data_tag_out   : std_logic_vector(1 downto 0)                := (others => '0');

    signal w_decimated_if_data_re_out    : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal w_decimated_if_data_im_out    : std_logic_vector(G_DATA_WIDTH - 1 downto 0) := (others => '0');
    signal w_decimated_if_data_valid_out : std_logic                                   := '0';
    signal w_decimated_if_data_tag_out   : std_logic_vector(1 downto 0)                := (others => '0');
    signal r_adc_valid                   : std_logic                                   := '0';
    signal r_adc_valid_counter           : unsigned(1 downto 0)                        := (others => '0'); -- count ADC valids for DMA sync
    signal r_tx_sel                      : std_logic                                   := '0';
    -------------
    -- Attributes
    -------------
    attribute ASYNC_REG                                                      : string;
    attribute ASYNC_REG of r_ramp_en_meta, r_ramp_en                         : signal is "TRUE";
    attribute ASYNC_REG of r_nco_en_meta, r_nco_en                           : signal is "TRUE";
    attribute ASYNC_REG of r_tx_src_meta, r_tx_src                           : signal is "TRUE";
    attribute ASYNC_REG of r_triangle_en_meta, r_triangle_en                 : signal is "TRUE";
    attribute ASYNC_REG of r_rx_dbg_mux_meta, r_rx_dbg_mux                   : signal is "TRUE";
    attribute ASYNC_REG of r_sync_src_meta, r_sync_src                       : signal is "TRUE";
    attribute ASYNC_REG of r_tdm_en_meta, r_tdm_en                           : signal is "TRUE";
    attribute ASYNC_REG of r_commit_meta, r_commit_b                         : signal is "TRUE";
    attribute ASYNC_REG of r_dac_en0_meta, r_dac_en0_sync                    : signal is "TRUE";
    attribute ASYNC_REG of r_chirp_counter_gray_meta, r_chirp_counter_gray_b : signal is "TRUE";
    attribute ASYNC_REG of r_valid_counter_gray_meta, r_valid_counter_gray_b : signal is "TRUE";
    attribute ASYNC_REG of r_if_sel_meta, r_if_sel                           : signal is "TRUE";
    attribute ASYNC_REG of r_decim_sel_meta, r_decim_sel                     : signal is "TRUE";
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
    w_commit_re <= r_commit_b xor r_commit_b_d1;
    -- Ramp debug: the sample carrying the period tag IS the ramp origin, so the
    -- value is taken combinatorially and the counter reloads at 1 behind it.
    -- Registering a reset instead would put 0 on the sample AFTER the tag, i.e.
    -- the tagged sample would still hold the previous leg's last value
    w_ramp_restart <= r_nco_en and w_chirp_gen_data_out_valid and w_chirp_gen_data_out_tag(1);
    w_ramp_value   <= (others => '0') when (w_ramp_restart = '1') else
        r_ramp_counter;
    w_out_tag <= w_decimated_if_data_tag_out when (r_decim_sel = '1') else
        r_mux_adc_tag;
    -- Axi connections
    s_axi_rvalid  <= r_rvalid;
    s_axi_arready <= r_arready;
    s_axi_awready <= r_awready_wready;
    s_axi_wready  <= r_awready_wready;
    s_axi_bvalid  <= r_bvalid;
    o_adc_valid   <= r_adc_valid;
    o_tx_sel      <= r_tx_sel;
    -- ==========================================================================
    p_axi_read : process (s_axi_aclk, s_axi_aresetn)
    begin
        if (s_axi_aresetn = '0') then
            r_arready   <= '0';
            r_rvalid    <= '0';
            s_axi_rdata <= (others => '0');
            s_axi_rresp <= (others => '0');
        elsif rising_edge(s_axi_aclk) then
            ------------------
            -- RADDR / RDATA
            ------------------
            if (s_axi_rready = '1') and (r_rvalid = '1') then
                r_rvalid <= '0';
            end if;

            -- Note: gating on rvalid forces master to consume data before new addr
            r_arready <= s_axi_arvalid and not(r_arready) and not(r_rvalid);
            if (r_arready = '1') then
                r_rvalid <= '1';
                case s_axi_araddr is
                    when x"00" =>
                        s_axi_rdata <= C_MAGIC;
                    when x"04" =>
                        s_axi_rdata <= r_ctrl;
                    when x"08" =>
                        s_axi_rdata <= r_scratch;
                    when x"0C" =>
                        s_axi_rdata <= std_logic_vector(f_gray2bin(r_valid_counter_gray_b));
                    when x"10" =>
                        -- FTW_START
                        s_axi_rdata <= std_logic_vector(r_ftw_start);
                    when x"14" =>
                        -- FTW_SLOPE
                        s_axi_rdata <= std_logic_vector(r_ftw_slope);
                    when x"18" =>
                        -- SWEEP_LEN
                        s_axi_rdata <= std_logic_vector(r_sweep_len);
                    when x"1C" =>
                        -- CHIRP_COUNT
                        s_axi_rdata <= std_logic_vector(f_gray2bin(r_chirp_counter_gray_b));
                        -- when x"20" => COMMIT
                    when x"24" =>
                        -- DECHIRP_DLY
                        s_axi_rdata <= std_logic_vector(r_dechirp_dly);
                    when x"28" =>
                        -- DECIM_SEL
                        s_axi_rdata <= std_logic_vector(r_decim_sel_slv);
                    when x"2C" =>
                        -- IF_SEL
                        s_axi_rdata <= std_logic_vector(r_if_sel_slv);
                    when x"34" =>
                        -- STATUS (read-only)
                        --   bit 0 = axi_ad9361 dac_enable_i0.
                        s_axi_rdata    <= (others => '0');
                        s_axi_rdata(0) <= r_dac_en0_sync;
                    when others =>
                        s_axi_rdata <= x"DEADC0DE";
                end case;
            end if;

            -----------
            -- RRESP
            -----------
            s_axi_rresp <= (others => '0'); -- always OK (00) 

        end if;
    end process p_axi_read;
    -- ==========================================================================
    p_axi_write : process (s_axi_aclk, s_axi_aresetn)
    begin
        if (s_axi_aresetn = '0') then
            r_awready_wready <= '0';
            r_bvalid         <= '0';
            r_ctrl           <= (others => '0');
            r_scratch        <= (others => '0');
            s_axi_bresp      <= (others => '0');
        elsif rising_edge(s_axi_aclk) then
            ------------------
            -- WADDR / WDATA
            ------------------
            if (s_axi_bready = '1') and (r_bvalid = '1') then
                r_bvalid <= '0';
            end if;

            -- Note: gating on bvalid forces master to consume bresp before writing more data
            r_awready_wready <= s_axi_awvalid and s_axi_wvalid and not(r_awready_wready) and not(r_bvalid);
            if (r_awready_wready = '1') then
                r_bvalid <= '1';
                case s_axi_awaddr is
                    when x"04" =>
                        r_ctrl <= s_axi_wdata;
                    when x"08" =>
                        r_scratch <= s_axi_wdata;
                        -- when x"0C" => valid count
                    when x"10" =>
                        r_ftw_start <= s_axi_wdata;
                    when x"14" =>
                        r_ftw_slope <= s_axi_wdata;
                    when x"18" =>
                        r_sweep_len <= s_axi_wdata;
                        -- when x"1C" => chirp count
                    when x"20" =>
                        r_commit_a <= not(r_commit_a);
                    when x"24" =>
                        r_dechirp_dly <= s_axi_wdata;
                    when x"28" =>
                        r_decim_sel_slv <= s_axi_wdata;
                    when x"2C" =>
                        r_if_sel_slv <= s_axi_wdata;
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
            -- RAMP EN
            r_ramp_en_meta <= r_ctrl(0);
            r_ramp_en      <= r_ramp_en_meta;
            -- NCO EN
            r_nco_en_meta <= r_ctrl(1);
            r_nco_en      <= r_nco_en_meta;
            -- TX SRC SEL
            r_tx_src_meta <= r_ctrl(2);
            r_tx_src      <= r_tx_src_meta;
            -- TRIANGLE EN
            r_triangle_en_meta <= r_ctrl(3);
            r_triangle_en      <= r_triangle_en_meta;
            -- RX DBG MUX
            r_rx_dbg_mux_meta <= r_ctrl(4);
            r_rx_dbg_mux      <= r_rx_dbg_mux_meta;
            -- SYNC SRC
            r_sync_src_meta <= r_ctrl(5);
            r_sync_src      <= r_sync_src_meta;
            -- TDM EN
            r_tdm_en_meta <= r_ctrl(6);
            r_tdm_en      <= r_tdm_en_meta;
            -- Commit toggle
            r_commit_meta <= r_commit_a;
            r_commit_b    <= r_commit_meta;
            -- IF SEL
            r_if_sel_meta <= r_if_sel_slv(0);
            r_if_sel      <= r_if_sel_meta;
            -- DECIM SEL
            r_decim_sel_meta <= r_decim_sel_slv(0);
            r_decim_sel      <= r_decim_sel_meta;
        end if;
    end process p_cdc_a;
    -- ==========================================================================
    -- l_clk -> s_axi_aclk 
    p_cdc_b : process (s_axi_aclk)
    begin
        if rising_edge(s_axi_aclk) then
            -- Valid Counter
            r_valid_counter_gray_meta <= r_valid_counter_gray_a;
            r_valid_counter_gray_b    <= r_valid_counter_gray_meta;
            -- Chirp Counter
            -- TODO needs correct constrs
            r_chirp_counter_gray_meta <= r_chirp_counter_gray_a;
            r_chirp_counter_gray_b    <= r_chirp_counter_gray_meta;
            -- DAC enable status (single async bit -> 2-FF sync)
            r_dac_en0_meta <= i_dac_enable_0;
            r_dac_en0_sync <= r_dac_en0_meta;
        end if;
    end process p_cdc_b;
    -- ==========================================================================
    p_main_lclk : process (l_clk)
    begin
        if rising_edge(l_clk) then
            -- ---------------------------------------
            -- Default
            -- ---------------------------------------
            -- ADC
            r_adc_valid <= r_mux_adc_valid; -- r_adc_valid tracks whatever is really reaching o_adc_data
            -- IQ Ch 1
            o_adc_data_0   <= r_mux_adc_data_0;
            o_adc_data_1   <= r_mux_adc_data_1;
            r_adc_enable_0 <= i_adc_enable_0;
            r_adc_enable_1 <= i_adc_enable_1;
            o_adc_enable_0 <= r_adc_enable_0;
            o_adc_enable_1 <= r_adc_enable_1;
            -- IQ Ch 2
            r_adc_data_2   <= i_adc_data_2;
            r_adc_data_3   <= i_adc_data_3;
            o_adc_data_2   <= r_adc_data_2;
            o_adc_data_3   <= r_adc_data_3;
            r_adc_enable_2 <= i_adc_enable_2;
            r_adc_enable_3 <= i_adc_enable_3;
            o_adc_enable_2 <= r_adc_enable_2;
            o_adc_enable_3 <= r_adc_enable_3;
            -- DAC
            o_dac_data_0 <= i_dac_data_0;
            o_dac_data_1 <= i_dac_data_1;
            -- TDD
            o_dma_sync <= i_tdd_sync;

            -- ---------------------------------------
            -- Mux ADC data
            -- ---------------------------------------
            if (r_ramp_en = '1') then
                -- Ramp debug (probably remove)
                r_mux_adc_data_0 <= std_logic_vector(w_ramp_value(o_adc_data_0'range));
                r_mux_adc_data_1 <= std_logic_vector(w_ramp_value(o_adc_data_1'range));
                r_mux_adc_tag    <= w_chirp_gen_data_out_tag; -- Tag/valid come from the NCO, same as rx_dbg_mux below 
                r_mux_adc_valid  <= w_chirp_gen_data_out_valid;
            elsif (r_rx_dbg_mux = '1') then
                -- NCO on ADC output for debug
                r_mux_adc_data_0 <= std_logic_vector(w_chirp_gen_data_out_re(o_adc_data_0'range));
                r_mux_adc_data_1 <= std_logic_vector(w_chirp_gen_data_out_im(o_adc_data_1'range));
                r_mux_adc_tag    <= w_chirp_gen_data_out_tag; -- Tag/valid come from the NCO
                r_mux_adc_valid  <= w_chirp_gen_data_out_valid;
            elsif (r_if_sel = '1') then
                -- De-chirped IF on ADC output
                r_mux_adc_data_0 <= w_dechirped_if_data_re_out;
                r_mux_adc_data_1 <= w_dechirped_if_data_im_out;
                r_mux_adc_tag    <= w_dechirped_if_data_tag_out;
                r_mux_adc_valid  <= w_dechirped_if_data_valid_out;
            else
                -- Raw passthrough 
                r_mux_adc_data_0 <= i_adc_data_0;
                r_mux_adc_data_1 <= i_adc_data_1;
                r_mux_adc_tag    <= w_chirp_gen_data_out_tag; -- Tag comes from the raw NCO, same as ramp_en/rx_dbg_mux above 
                r_mux_adc_valid  <= i_adc_valid;
            end if;

            -- ---------------------------------------
            -- Mux DAC data
            -- ---------------------------------------
            if (r_tx_src = '1') then
                o_dac_data_0 <= w_chirp_gen_data_out_re(o_dac_data_0'range);
                o_dac_data_1 <= w_chirp_gen_data_out_im(o_dac_data_1'range);
            end if;

            -- ---------------------------------------
            -- Valid Counter
            -- ---------------------------------------
            if (i_adc_valid = '1') then
                r_valid_counter_a      <= r_valid_counter_a + 1;
                r_valid_counter_gray_a <= f_bin2gray(r_valid_counter_a + 1);
            end if;

            -- ---------------------------------------
            -- Ramp debug counter. Advances on the same strobe the ramp mux
            -- emits on:
            --   nco_en=1 -> w_chirp_gen_data_out_valid, the mux's own valid in
            --               ramp mode (guide 7.1 runs ramp_en|nco_en).
            --   nco_en=0 -> i_adc_valid, so the mux-priority sanity check
            --               (ramp_en beats rx_dbg_mux, NCO idle so it emits no
            --               valids at all) still sees the counter move.
            -- ---------------------------------------
            if (r_nco_en = '1') then
                if (w_chirp_gen_data_out_valid = '1') then
                    if (w_ramp_restart = '1') then
                        r_ramp_counter <= to_unsigned(1, r_ramp_counter'length);
                    else
                        r_ramp_counter <= r_ramp_counter + 1;
                    end if;
                end if;
            elsif (i_adc_valid = '1') then
                r_ramp_counter <= r_ramp_counter + 1;
            end if;

            -- ---------------------------------------
            -- Detect rising edge of commit
            -- ---------------------------------------
            r_commit_b_d1 <= r_commit_b;
            if (w_commit_re = '1') then
                r_cfg_valid <= '1';
            end if;

            -- ---------------------------------------
            -- Set new NCO registers
            -- ---------------------------------------
            if (r_cfg_valid = '1') and (w_chirp_gen_cfg_ready_out = '1') then
                r_cfg_valid <= '0';
            end if;

            -- ---------------------------------------
            -- Chirp counter
            -- ---------------------------------------
            if (w_chirp_gen_data_out_valid = '1') and (w_chirp_gen_data_out_new_period = '1') then
                r_chirp_counter        <= r_chirp_counter + 1;
                r_chirp_counter_gray_a <= f_bin2gray(r_chirp_counter + 1);
            end if;

            -- ---------------------------------------
            -- TX select: antenna of the sample on the DAC
            -- ---------------------------------------
            if (r_tdm_en = '0') then
                r_tx_sel <= '0';
            elsif (w_chirp_gen_data_out_valid = '1') then
                r_tx_sel <= w_chirp_gen_data_out_antenna_sel;
            end if;

            -- ---------------------------------------
            -- TDD Mux
            -- ---------------------------------------
            if (r_sync_src = '1') then
                o_dma_sync <= w_out_tag(1) or r_final_data_out_new_period;
            end if;

            -- ---------------------------------------
            -- Decimation select
            -- ---------------------------------------
            if (r_decim_sel = '1') then
                o_adc_data_0 <= w_decimated_if_data_re_out;
                o_adc_data_1 <= w_decimated_if_data_im_out;
                r_adc_valid  <= w_decimated_if_data_valid_out;
            end if;
        end if;
    end process p_main_lclk;
    -- ==========================================================================
    -- DMA sync latched until two output valids have passed so it overlaps one cpack pair
    p_dma_sync_latch : process (l_clk)
    begin
        if rising_edge(l_clk) then
            -- Latch new period signal for DMA sync
            r_final_data_out_new_period <= w_out_tag(1) or r_final_data_out_new_period;
            -- Count ADC valids
            if (r_adc_valid = '1') and (r_final_data_out_new_period = '1') then
                r_adc_valid_counter <= r_adc_valid_counter + 1;
                if (r_adc_valid_counter >= 1) then
                    r_adc_valid_counter         <= (others => '0');
                    r_final_data_out_new_period <= '0';
                end if;
            end if;
        end if;
    end process p_dma_sync_latch;
    -- ==========================================================================
    chirp_generator_inst : entity work.chirp_generator
        generic map(
            G_DATA_WIDTH => G_DATA_WIDTH,
            G_INIT_FILE  => G_DDS_INIT_FILE
        )
        port map
        (
            l_clk  => l_clk,
            enable => r_nco_en,
            -- Config
            i_cfg_ftw_start   => r_ftw_start,
            i_cfg_ftw_slope   => r_ftw_slope,
            i_cfg_chirp_len   => r_sweep_len,
            i_cfg_triangle_en => r_triangle_en,
            i_cfg_tdm_en      => r_tdm_en,
            i_cfg_valid       => r_cfg_valid,
            o_cfg_ready       => w_chirp_gen_cfg_ready_out,
            -- New sample request
            i_new_sample_request => i_dac_valid_0,
            -- Output data
            o_data_re          => w_chirp_gen_data_out_re,
            o_data_im          => w_chirp_gen_data_out_im,
            o_data_valid       => w_chirp_gen_data_out_valid,
            o_data_new_leg     => w_chirp_gen_data_out_new_leg,
            o_data_new_period  => w_chirp_gen_data_out_new_period,
            o_data_antenna_sel => w_chirp_gen_data_out_antenna_sel
        );
    w_chirp_gen_data_out_tag <= (
        0 => w_chirp_gen_data_out_new_leg,
        1 => w_chirp_gen_data_out_new_period
        );
    -- ==========================================================================
    -- Mixer de-chirp
    mixer_dechirp_inst : entity work.mixer_dechirp
        generic map(
            G_DATA_WIDTH => G_DATA_WIDTH,
            G_MAX_DELAY  => G_MAX_DELAY
        )
        port map
        (
            clk   => l_clk,
            reset => '0',
            -- Delay
            i_ctrl_delay       => r_dechirp_dly(integer(ceil(log2(real(G_MAX_DELAY)))) - 1 downto 0),
            i_ctrl_delay_valid => r_cfg_valid,
            -- Tx
            i_tx_data_re    => w_chirp_gen_data_out_re,
            i_tx_data_im    => w_chirp_gen_data_out_im,
            i_tx_data_tag   => w_chirp_gen_data_out_tag,
            i_tx_data_valid => w_chirp_gen_data_out_valid,
            -- Rx
            i_rx_data_re    => i_adc_data_0,
            i_rx_data_im    => i_adc_data_1,
            i_rx_data_valid => i_adc_valid,
            -- Intermediate Frequency (IF) output
            o_if_data_re    => w_dechirped_if_data_re_out,
            o_if_data_im    => w_dechirped_if_data_im_out,
            o_if_data_tag   => w_dechirped_if_data_tag_out,
            o_if_data_valid => w_dechirped_if_data_valid_out
        );
    -- ==========================================================================
    -- Decimate IF output by /8
    halfband_decimate_re_inst : entity work.halfband_decimate
        generic map(
            G_DATA_WIDTH  => G_DATA_WIDTH,
            G_COEFF_WIDTH => 16,
            G_INIT_FILE   => G_DECIM_INIT_FILE
        )
        port map
        (
            clk => l_clk,
            -- Input
            i_tag   => r_mux_adc_tag,
            i_data  => r_mux_adc_data_0,
            i_valid => r_mux_adc_valid,
            -- Output
            o_tag   => w_decimated_if_data_tag_out,
            o_data  => w_decimated_if_data_re_out,
            o_valid => w_decimated_if_data_valid_out
        );
    halfband_decimate_im_inst : entity work.halfband_decimate
        generic map(
            G_DATA_WIDTH  => G_DATA_WIDTH,
            G_COEFF_WIDTH => 16,
            G_INIT_FILE   => G_DECIM_INIT_FILE
        )
        port map
        (
            clk => l_clk,
            -- Input
            i_tag   => r_mux_adc_tag,
            i_data  => r_mux_adc_data_1,
            i_valid => r_mux_adc_valid,
            -- Output
            o_tag   => open,
            o_data  => w_decimated_if_data_im_out,
            o_valid => open
        );
    -- ==========================================================================
end architecture;