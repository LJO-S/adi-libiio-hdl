onerror {resume}
quietly WaveActivateNextPane {} 0
add wave -noupdate -group TB /fmcw_core_tb/l_clk
add wave -noupdate -group TB /fmcw_core_tb/s_axi_aclk
add wave -noupdate -group TB /fmcw_core_tb/s_axi_aresetn
add wave -noupdate -group TB /fmcw_core_tb/s_axi_araddr
add wave -noupdate -group TB /fmcw_core_tb/s_axi_arprot
add wave -noupdate -group TB /fmcw_core_tb/s_axi_arvalid
add wave -noupdate -group TB /fmcw_core_tb/s_axi_arready
add wave -noupdate -group TB /fmcw_core_tb/s_axi_rdata
add wave -noupdate -group TB /fmcw_core_tb/s_axi_rvalid
add wave -noupdate -group TB /fmcw_core_tb/s_axi_rresp
add wave -noupdate -group TB /fmcw_core_tb/s_axi_rready
add wave -noupdate -group TB /fmcw_core_tb/s_axi_awaddr
add wave -noupdate -group TB /fmcw_core_tb/s_axi_awprot
add wave -noupdate -group TB /fmcw_core_tb/s_axi_awvalid
add wave -noupdate -group TB /fmcw_core_tb/s_axi_awready
add wave -noupdate -group TB /fmcw_core_tb/s_axi_wdata
add wave -noupdate -group TB /fmcw_core_tb/s_axi_wstrb
add wave -noupdate -group TB /fmcw_core_tb/s_axi_wvalid
add wave -noupdate -group TB /fmcw_core_tb/s_axi_wready
add wave -noupdate -group TB /fmcw_core_tb/s_axi_bresp
add wave -noupdate -group TB /fmcw_core_tb/s_axi_bvalid
add wave -noupdate -group TB /fmcw_core_tb/s_axi_bready
add wave -noupdate -group TB /fmcw_core_tb/i_adc_valid
add wave -noupdate -group TB /fmcw_core_tb/i_adc_data_0
add wave -noupdate -group TB /fmcw_core_tb/i_adc_data_1
add wave -noupdate -group TB /fmcw_core_tb/i_adc_enable_0
add wave -noupdate -group TB /fmcw_core_tb/i_adc_enable_1
add wave -noupdate -group TB /fmcw_core_tb/i_adc_data_2
add wave -noupdate -group TB /fmcw_core_tb/i_adc_data_3
add wave -noupdate -group TB /fmcw_core_tb/i_adc_enable_2
add wave -noupdate -group TB /fmcw_core_tb/i_adc_enable_3
add wave -noupdate -group TB /fmcw_core_tb/o_adc_valid
add wave -noupdate -group TB /fmcw_core_tb/o_adc_data_0
add wave -noupdate -group TB /fmcw_core_tb/o_adc_data_1
add wave -noupdate -group TB /fmcw_core_tb/o_adc_data_2
add wave -noupdate -group TB /fmcw_core_tb/o_adc_data_3
add wave -noupdate -group TB /fmcw_core_tb/o_adc_enable_0
add wave -noupdate -group TB /fmcw_core_tb/o_adc_enable_1
add wave -noupdate -group TB /fmcw_core_tb/o_adc_enable_2
add wave -noupdate -group TB /fmcw_core_tb/o_adc_enable_3
add wave -noupdate -group TB /fmcw_core_tb/i_dac_valid_0
add wave -noupdate -group TB /fmcw_core_tb/i_dac_data_0
add wave -noupdate -group TB /fmcw_core_tb/i_dac_data_1
add wave -noupdate -group TB /fmcw_core_tb/o_dac_data_0
add wave -noupdate -group TB /fmcw_core_tb/o_dac_data_1
add wave -noupdate -group TB /fmcw_core_tb/i_tdd_sync
add wave -noupdate -group TB /fmcw_core_tb/o_dma_sync
add wave -noupdate -group TB /fmcw_core_tb/tb_lclk_divider
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/l_clk
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_aclk
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_aresetn
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_araddr
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_arprot
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_arvalid
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_arready
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_rdata
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_rvalid
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_rresp
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_rready
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_awaddr
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_awprot
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_awvalid
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_awready
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_wdata
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_wstrb
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_wvalid
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_wready
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_bresp
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/s_axi_bvalid
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/s_axi_bready
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/i_adc_valid
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/i_adc_data_0
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/i_adc_data_1
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/i_adc_enable_0
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/i_adc_enable_1
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/i_adc_data_2
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/i_adc_data_3
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/i_adc_enable_2
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/i_adc_enable_3
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/o_adc_valid
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/o_adc_data_0
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/o_adc_data_1
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/o_adc_data_2
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/o_adc_data_3
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/o_adc_enable_0
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/o_adc_enable_1
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/o_adc_enable_2
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/o_adc_enable_3
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/i_dac_valid_0
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/i_dac_data_0
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/i_dac_data_1
add wave -noupdate -expand -group FMCW_CORE -expand -group Analog -format Analog-Step -height 84 -max 32766.000000000004 -min -32724.0 -radix decimal /fmcw_core_tb/fmcw_core_inst/o_dac_data_0
add wave -noupdate -expand -group FMCW_CORE -expand -group Analog -format Analog-Step -height 84 -max 32767.0 -min -32657.0 -radix decimal /fmcw_core_tb/fmcw_core_inst/o_dac_data_1
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/o_dac_data_0
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/o_dac_data_1
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/i_tdd_sync
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/o_dma_sync
add wave -noupdate -expand -group FMCW_CORE /fmcw_core_tb/fmcw_core_inst/o_tx_sel
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_arready
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_rvalid
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_awready_wready
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_bvalid
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_ctrl
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_scratch
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_valid_counter_a
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_valid_counter_gray_a
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_valid_counter_gray_meta
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_valid_counter_gray_b
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/r_ftw_start
add wave -noupdate -expand -group FMCW_CORE -radix hexadecimal /fmcw_core_tb/fmcw_core_inst/r_ftw_slope
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_sweep_len
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_dechirp_dly
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_decim_sel
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_if_sel
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_commit_a
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_chirp_counter
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_chirp_counter_gray_a
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_chirp_counter_gray_meta
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_chirp_counter_gray_b
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_ramp_en_meta
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_ramp_en
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_nco_en_meta
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_nco_en
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_tx_src_meta
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_tx_src
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_triangle_en_meta
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_triangle_en
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_rx_dbg_mux_meta
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_rx_dbg_mux
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_sync_src_meta
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_sync_src
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_commit_meta
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_commit_b
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_commit_b_d1
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/w_commit_re
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/r_cfg_valid
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/w_chirp_gen_data_out_re
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/w_chirp_gen_data_out_im
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/w_chirp_gen_data_out_valid
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/w_chirp_gen_data_out_new_period
add wave -noupdate -expand -group FMCW_CORE /fmcw_core_tb/fmcw_core_inst/w_chirp_gen_data_out_new_leg
add wave -noupdate -expand -group FMCW_CORE -radix decimal /fmcw_core_tb/fmcw_core_inst/w_chirp_gen_cfg_ready_out
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/l_clk
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/enable
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/i_cfg_ftw_start
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/i_cfg_ftw_slope
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/i_cfg_chirp_len
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/i_cfg_triangle_en
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/i_cfg_valid
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/o_cfg_ready
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/i_new_sample_request
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/o_data_re
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/o_data_im
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/o_data_valid
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/o_data_new_period
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/r_cfg_ready
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/r_chirp_sample_cnt
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/r_cfg_ftw_start_pending
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/r_cfg_ftw_start
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/r_cfg_ftw_slope_pending
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/r_cfg_ftw_slope
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/r_cfg_chirp_len_pending
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/r_cfg_chirp_len
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/r_cfg_triangle_en_pending
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/r_cfg_triangle_en
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/r_cfg_reset
add wave -noupdate -expand -group {CHIRP GEN} /fmcw_core_tb/fmcw_core_inst/chirp_generator_inst/r_cfg_ftw_hold
TreeUpdate [SetDefaultTree]
WaveRestoreCursors {{Cursor 1} {85282780 ps} 0}
quietly wave cursor active 1
configure wave -namecolwidth 279
configure wave -valuecolwidth 100
configure wave -justifyvalue left
configure wave -signalnamewidth 1
configure wave -snapdistance 10
configure wave -datasetprefix 0
configure wave -rowmargin 4
configure wave -childrowmargin 2
configure wave -gridoffset 0
configure wave -gridperiod 1
configure wave -griddelta 40
configure wave -timeline 0
configure wave -timelineunits ns
update
WaveRestoreZoom {49143084 ps} {121422476 ps}
