#!/usr/bin/env python3

# ============================================================
from pathlib import Path
from shutil import rmtree
from vunit import VUnit, VUnitCLI
from vunit.vivado import *
import random

# Seed random number generator for reproducibility
random.seed(42)

import sys

sys.path.append("../")
# antsdr-fmcw-radar/src/python - fabric_regs.py is the FTW conversion (guide Section 4.2)
sys.path.append(
    str(
        (
            Path(__file__).parent
            / ".."
            / ".."
            / ".."
            / ".."
            / ".."
            / ".."
            / "src"
            / "python"
        ).resolve()
    )
)
# e200/scripts - nco_reference.py's bit-true model + VUnit checker (this file's own sibling dir)
sys.path.append(str((Path(__file__).parent / ".." / "scripts").resolve()))

from common.fabric_regs import chirp_ftw
from nco_reference import nco_checker
from mixer_reference import mixer_checker, dechirp_checker, DELAY_OVERHEAD
from decimate_reference import (
    decimate_chain_checker,
    halfband_decimate_checker,
    DECIM_RATIO,
)
from ramp_reset_check import ramp_reset_post_check


# ============================================================
# Helper functions
def encode(config: dict) -> str:
    return ", ".join(["%s:%s" % (key, str(config[key])) for key in config])


# ============================================================
# Setup
cli = VUnitCLI(description="VUnit project with Vivado Synthesis support")
cli.parser.add_argument(
    "--synth",
    type=str,
    default=None,
    help="Run Vivado synthesis on the specified entity",
)
cli.parser.add_argument(
    "--batch",
    action="store_true",
    default=False,
    help="Run in batch mode",
)
args = cli.parse_args()

VU = VUnit.from_args(args=args, compile_builtins=False)
VU.add_vhdl_builtins()

# Enable location preprocessing but exclude all but check_false to make the example less bloated
VU.enable_location_preprocessing(
    exclude_subprograms=[
        "debug",
        "info",
        "check",
        "check_failed",
        "check_true",
        "check_implication",
        "check_stable",
        "check_equal",
        "check_not_unknown",
        "check_zero_one_hot",
        "check_one_hot",
        "check_next",
        "check_sequence",
        "check_relation",
    ]
)
VU.enable_check_preprocessing()

# ============================================================
# Directories

# Source directory
src_dir = (Path(__file__).parent / ".." / "src").resolve()

# Testbench directory
tb_dir = (Path(__file__).parent).resolve()

# Waveform .do directory
wave_dir = (Path(__file__).parent / "wave").resolve()

lib = VU.add_library("lib")

# ============================================================
# Add sources
for src_file in src_dir.rglob("*.vhd"):
    lib.add_source_files(src_file)

# ============================================================
# Add testbenches
for tb_file in tb_dir.rglob("tb_*"):
    if tb_file.parent.name == "xsim-tests":
        # Vivado XSIM files
        continue
    if tb_file.is_relative_to(tb_dir / "vunit_out"):
        # Skipping vunit_out directory
        continue
    if tb_file.is_relative_to(tb_dir / "wave"):
        # Skipping .do directory
        continue
    lib.add_source_files(tb_file)

# ============================================================
# Add waves
for tb in lib.get_test_benches():
    wave_do = wave_dir / f"{tb.name}.do"
    if wave_do.is_file():
        print(f"- Found existing .do file at: {wave_do}\r")
        tb.set_sim_option("modelsim.init_file.gui", "launch.tcl")
        tb.set_sim_option(
            "modelsim.vsim_flags.gui",
            [
                "-t 1ps",
                "-fsmdebug",
                '-voptargs="+acc"',
                "-coverage",
                "-debugDB",
                "-do",
                f"{{{wave_do.as_posix()}}}",
            ],
        )
    else:
        print(f"- No existing .do file for {tb.name}. Running add_waveforms.tcl\r")
        tb.set_sim_option("modelsim.init_file.gui", "add_waveforms.tcl")
        tb.set_sim_option(
            "modelsim.vsim_flags.gui",
            ["-t 1ps", "-fsmdebug", '-voptargs="+acc"', "-coverage", "-debugDB"],
        )
# ============================================================
# Add test configs
testbench = lib.entity("fmcw_core_tb")
test = testbench.test("auto")

# Small synthetic sweep for a fast sim and not the radar's real B/T/FS (100 us
# at 56.6 MSPS would be 5660 samples/leg). FS/BW kept at realistic values so
# the FTW math below is exercised the same way it will be in the field.
# chirp_ftw takes the sweep length in samples, as register_image does.
TB_FS_HZ = 56.6e6
TB_BW_HZ = 50e6
TB_SWEEP_LEN = 64

nco_checker_obj = nco_checker()

_base_sweep_len = TB_SWEEP_LEN
_base_ftw_start, _base_ftw_slope = chirp_ftw(TB_BW_HZ, _base_sweep_len, TB_FS_HZ)

# decode() in the tb reads the set-B / commit_at / dechirp / dma-sync keys at
# elaboration time for every config, but only commit-atomicity / dechirp /
# period-framing use them. Everything else gets these harmless placeholders
# (echo_delay must be >= 1: it is a delay-line index in the tb).
# if_sel/adc_phase/pack_phase default to today's behaviour: ADC passthrough,
# ADC and DAC strobes in phase, cpack pair phase as it falls out of reset.
COMMIT_KEYS_UNUSED = dict(
    ftw_start_b=0,
    ftw_slope_b=0,
    chirp_len_b=0,
    commit_at=0,
    dechirp_dly=0,
    echo_delay=1,
    if_sel=0,
    adc_phase=0,
    pack_phase=0,
    decim_sel=0,
)

BASE_CONFIG = dict(
    ftw_start=_base_ftw_start,
    ftw_slope=_base_ftw_slope,
    chirp_len=_base_sweep_len,
    triangle_en=0,
    tdm_en=0,
    capture_samples=8 * _base_sweep_len + 4,
    **COMMIT_KEYS_UNUSED,
)
testbench.set_generic("G_TB_CONFIG", encode(BASE_CONFIG))

# Drop the DDS ROM into each config's sim dir
testbench.set_pre_config(nco_checker_obj.pre_config_wrapper())

for name, triangle_en in [("sawtooth", 0), ("triangle", 1)]:
    sweep_len = TB_SWEEP_LEN
    ftw_start, ftw_slope = chirp_ftw(TB_BW_HZ, sweep_len, TB_FS_HZ)

    config = dict(
        ftw_start=ftw_start,
        ftw_slope=ftw_slope,
        chirp_len=sweep_len,
        triangle_en=triangle_en,
        tdm_en=0,
        # More than one period, so the wraparound (and for triangle, the
        # leg turnaround too) is actually exercised, not just the first
        # sweep from a clean reset.
        capture_samples=8 * sweep_len + 4,
        **COMMIT_KEYS_UNUSED,
    )

    test.add_config(
        name=name,
        generics=dict(G_TB_CONFIG=encode(config)),
        pre_config=nco_checker_obj.pre_config_wrapper(),
        post_check=nco_checker_obj.post_check_wrapper(a_cfg=config, a_fs_hz=TB_FS_HZ),
    )

# ------------------
# strobe-drop
# ------------------
# Sawtooth NCO run (BASE_CONFIG is exactly that),
# but the tb suppresses i_dac_valid_0 for a stretch mid-capture. Gating the
# strobe must not perturb the sample sequence, so the reference is unchanged
# and post_check is reused verbatim - a phase/FTW/counter drift during the gap
# surfaces as mismatches from the drop point on.
testbench.test("strobe-drop").add_config(
    name="sawtooth",
    generics=dict(G_TB_CONFIG=encode(BASE_CONFIG)),
    pre_config=nco_checker_obj.pre_config_wrapper(),
    post_check=nco_checker_obj.post_check_wrapper(a_cfg=BASE_CONFIG, a_fs_hz=TB_FS_HZ),
)

# ------------------
# commit-atomicity
# ------------------
# Start on set A, then mid-run write set B to
# FTW_START/SLOPE/SWEEP_LEN + COMMIT. A sawtooth commit lands exactly at the
# next period boundary k (phase -> 0, r_ftw reloads FTW_START), so the
# reference is A for [0, k) and B for [k, n). B differs in all three fields
# (half the BW, shorter sweep) to exercise the full atomic reload. commit_at
# is early in period 1 so the AXI burst + CDC settle well before k.
_ca_b_len = 48
_ca_b_start, _ca_b_slope = chirp_ftw(TB_BW_HZ / 2, _ca_b_len, TB_FS_HZ)
CA_COMMIT_AT = _base_sweep_len + _base_sweep_len // 4  # 80
CA_K = _base_sweep_len * -(-(CA_COMMIT_AT + 1) // _base_sweep_len)  # 128
CA_CAPTURE = 8 * _base_sweep_len + 4  # 516

commit_cfg = dict(
    ftw_start=_base_ftw_start,
    ftw_slope=_base_ftw_slope,
    chirp_len=_base_sweep_len,
    triangle_en=0,
    tdm_en=0,
    capture_samples=CA_CAPTURE,
    ftw_start_b=_ca_b_start,
    ftw_slope_b=_ca_b_slope,
    chirp_len_b=_ca_b_len,
    commit_at=CA_COMMIT_AT,
    dechirp_dly=0,
    echo_delay=1,
    if_sel=0,
    adc_phase=0,
    pack_phase=0,
    decim_sel=0,
)
testbench.test("commit-atomicity").add_config(
    name="sawtooth",
    generics=dict(G_TB_CONFIG=encode(commit_cfg)),
    pre_config=nco_checker_obj.pre_config_wrapper(),
    post_check=nco_checker_obj.commit_post_check_wrapper(
        a_cfg_a=dict(
            ftw_start=_base_ftw_start,
            ftw_slope=_base_ftw_slope,
            chirp_len=_base_sweep_len,
            capture_samples=CA_CAPTURE,
        ),
        a_cfg_b=dict(
            ftw_start=_ca_b_start,
            ftw_slope=_ca_b_slope,
            chirp_len=_ca_b_len,
        ),
        a_commit_k=CA_K,
        a_fs_hz=TB_FS_HZ,
    ),
)

# ------------------
# period-framing
# ------------------
# Sawtooth NCO
# run (BASE_CONFIG) with CTRL_SYNC_SRC set so o_dma_sync carries
# chirp_generator's new_period marker. The tb logs it as output_data.txt's 3rd
# column and reads CHIRP_COUNT (0x1C, gray-synced) with the NCO frozen at both
# ends. post_check checks the NCO samples bit-exact and one uniformly-spaced
# o_dma_sync RUN per period (fmcw_core stretches the sync across a cpack pair).
#
# The four configs are the cross of the two things that are re-rolled at every
# start() on hardware and together caused the hang:
#   if_sel     - o_adc_valid latency, 1 l_clk (passthrough) vs 7 (dechirped IF)
#   pack_phase - which o_adc_valid util_cpack calls the 2nd of its 2-sample
#                pair, i.e. which cycle actually carries a beat
# The ADC strobe counter is additionally de-phased from the DAC one by
# FRAMING_ADC_PHASE in all four, so no config can pass by strobe alignment.
# The stretched o_dma_sync must overlap a beat in every one of them.
FRAMING_ADC_PHASE = 5  # < C_ADC_VALID_PERIOD (16) in the tb

FRAMING_MODES = (("sawtooth", 0, 0), ("tdm", 0, 1), ("tri-tdm", 1, 1))

for _mode, _tri, _tdm in FRAMING_MODES:
    for _if_sel in (0, 1):
        for _pack_phase in (0, 1):
            _fr_cfg = dict(
                BASE_CONFIG,
                triangle_en=_tri,
                tdm_en=_tdm,
                if_sel=_if_sel,
                adc_phase=FRAMING_ADC_PHASE,
                pack_phase=_pack_phase,
            )
            # if_sel=1 reads o_dma_sync's trigger off the dechirped/decimated
            # tag (fmcw_core p_main_lclk, guide 3.2), which has been through
            # mixer_dechirp's own DELAY_OVERHEAD (its docstring: 1 shift-in + 1
            # output register) - if_sel=0 uses the raw NCO tag directly, offset
            # 0. Measured on hardware/sim as a clean, pack_phase-independent
            # constant, matching DELAY_OVERHEAD exactly.
            _expect_offset = DELAY_OVERHEAD if _if_sel else 0
            testbench.test("period-framing").add_config(
                name=f"{_mode}-ifsel{_if_sel}-pack{_pack_phase}",
                generics=dict(G_TB_CONFIG=encode(_fr_cfg)),
                pre_config=nco_checker_obj.pre_config_wrapper(),
                post_check=nco_checker_obj.framing_post_check_wrapper(
                    a_cfg=_fr_cfg, a_fs_hz=TB_FS_HZ, a_expect_offset=_expect_offset
                ),
            )

# I5 3.4 "Sync at decimated rate": the cpack beat check at decim_sel=1, if_sel=1.
# Two adc_phases so no config passes by strobe alignment.
FRAMING_ADC_PHASE_DECIM = 9  # different residue mod 8 than FRAMING_ADC_PHASE

for _mode, _tri, _tdm in FRAMING_MODES:
    for _pack_phase in (0, 1):
        for _adc_phase in (FRAMING_ADC_PHASE, FRAMING_ADC_PHASE_DECIM):
            _fr_dec_cfg = dict(
                BASE_CONFIG,
                triangle_en=_tri,
                tdm_en=_tdm,
                if_sel=1,
                adc_phase=_adc_phase,
                pack_phase=_pack_phase,
                decim_sel=1,
            )
            # Measured, not derived: decim_sel=1 adds DECIM_RATIO rows (the restart veto chain
            # explains 7 of the 8). Rows are DAC strobes, 16 l_clk apart, and the 3 product-register
            # clocks (one per stage) push the sync across one more row at adc_phase 9 but not at 5.
            _expect_offset = (
                DELAY_OVERHEAD + DECIM_RATIO + (_adc_phase == FRAMING_ADC_PHASE_DECIM)
            )
            testbench.test("period-framing").add_config(
                name=f"{_mode}-ifsel1-decim1-pack{_pack_phase}-adc{_adc_phase}",
                generics=dict(G_TB_CONFIG=encode(_fr_dec_cfg)),
                pre_config=nco_checker_obj.pre_config_wrapper(),
                post_check=nco_checker_obj.framing_post_check_wrapper(
                    a_cfg=_fr_dec_cfg, a_fs_hz=TB_FS_HZ, a_expect_offset=_expect_offset
                ),
            )

# ------------------
# dechirp (integration)
# ------------------
# NCO -> internal delay_line -> mixer -> IF_SEL mux ->
# o_adc_data. The tb feeds i_adc_data a DECHIRP_ECHO-sample-delayed copy of
# o_dac_data (echo shift register), writes DECHIRP_DLY (0x24) + IF_SEL (0x2C),
# and captures o_adc_data_* on o_adc_valid. This is a plumbing/spectral check,
# not bit-exact (mixer_dechirp_tb owns the numerics): the IF must be a clean
# tone at the beat bin for the (echo - dechirp_dly) residual.
DECHIRP_SWEEP_LEN = 256
DECHIRP_ECHO = 20
DECHIRP_DLY = 4
_dc_len = DECHIRP_SWEEP_LEN
_dc_start, _dc_slope = chirp_ftw(TB_BW_HZ, _dc_len, TB_FS_HZ)

dechirp_checker_obj = dechirp_checker()
for _name, _tri, _caps in [("sawtooth", 0, 4), ("triangle", 1, 8)]:
    # triangle: chirp_len is one leg, period = 2 legs; capture more windows so
    # the |FFT| average over one-leg windows still resolves the beat cleanly
    # (down-leg windows peak in the mirror half; the check reads the lower half).
    _caps_n = _caps * DECHIRP_SWEEP_LEN
    _cfg = dict(
        ftw_start=_dc_start,
        ftw_slope=_dc_slope,
        chirp_len=_dc_len,
        triangle_en=_tri,
        tdm_en=0,
        capture_samples=_caps_n,
        ftw_start_b=0,
        ftw_slope_b=0,
        chirp_len_b=0,
        commit_at=0,
        dechirp_dly=DECHIRP_DLY,
        echo_delay=DECHIRP_ECHO,
        # Placeholders: the dechirp test writes IF_SEL=1 itself (it has no
        # meaning with IF_SEL=0) and never reads these keys. Only
        # period-framing drives IF_SEL / the strobe phases from the config.
        if_sel=0,
        adc_phase=0,
        pack_phase=0,
        decim_sel=0,
    )
    testbench.test("dechirp").add_config(
        name=_name,
        generics=dict(G_TB_CONFIG=encode(_cfg)),
        pre_config=dechirp_checker_obj.pre_config_wrapper(),
        post_check=dechirp_checker_obj.post_check_wrapper(
            chirp_len=_dc_len,
            echo_delay=DECHIRP_ECHO,
            dechirp_dly=DECHIRP_DLY,
            capture_samples=_caps_n,
            fs_hz=TB_FS_HZ,
            bw_hz=TB_BW_HZ,
        ),
    )

# ------------------
# Decimate
# ------------------
# decimate-legs (I5 3.4 "Samples per leg"): chirp_len=262 is deliberately not
# a multiple of 8, so the decimator's restart (halfband_decimate_stage's one
# actual logic change vs the upstream fpga-filters fork) absorbs an irregular
# gap every leg. Cross of decim_sel (bypass vs /8) x triangle_en (period = 1
# leg vs 2 legs) proves the restart chains down all three stages and across a
# triangle turnaround, not just a plain sawtooth. Expected valids per
# o_dma_sync period window: 262/524 at decim_sel=0, 32/64 at decim_sel=1.
DECIMATE_LEGS_LEN = 262
_dl_len = DECIMATE_LEGS_LEN
_dl_start, _dl_slope = chirp_ftw(TB_BW_HZ, _dl_len, TB_FS_HZ)

# Sweep chirp_len mod 8 (0, 1, 6, 7), the gap the restart absorbs; all give 32 per leg.
DECIMATE_LEGS_LENS = (256, 257, 262, 263)

for _legs_len in DECIMATE_LEGS_LENS:
    _ll_len = _legs_len
    _ll_start, _ll_slope = chirp_ftw(TB_BW_HZ, _ll_len, TB_FS_HZ)
    for _mode, _tri, _tdm in (("sawtooth", 0, 0), ("triangle", 1, 0), ("tdm", 0, 1), ("tri-tdm", 1, 1)):
        for _dsel in (0, 1):
            _dl_cfg = dict(
                ftw_start=_ll_start,
                ftw_slope=_ll_slope,
                chirp_len=_ll_len,
                triangle_en=_tri,
                tdm_en=_tdm,
                # unused: the decimate-legs branch grades o_dma_sync windows
                # and never arms the capture. decode() still needs the key.
                capture_samples=0,
                ftw_start_b=0,
                ftw_slope_b=0,
                chirp_len_b=0,
                commit_at=0,
                dechirp_dly=DECHIRP_DLY,
                echo_delay=DECHIRP_ECHO,
                if_sel=0,
                adc_phase=0,
                pack_phase=0,
                decim_sel=_dsel,
            )
            testbench.test("decimate-legs").add_config(
                name=f"{_mode}-decim{_dsel}-len{_ll_len}",
                generics=dict(G_TB_CONFIG=encode(_dl_cfg)),
                # dumps dds_init.txt AND HBF_16_*.txt into output_path - both
                # G_DDS_INIT_FILE and G_DECIM_INIT_FILE resolve there, so
                # without it the DDS ROM and the halfband taps come up empty.
                pre_config=dechirp_checker_obj.pre_config_wrapper(),
            )

# decimate-chain (I5 3.4 "Chain bit-exact"): capture the SAME NCO+mixer IF
# stream through the decimator twice - decim_sel=0 (passthrough) then live
# (decim_sel=1, DECIMATE_SEL being live not commit-latched) - and feed the
# passthrough capture into decimate_golden as decimate_chain_checker's input,
# instead of also modelling NCO+mixer here: mixer_dechirp_tb already owns
# that numerics, what's unproven is the decimator in situ. Reuses _dl_*
# (chirp_len=262) so it exercises the same irregular-gap restart as
# decimate-legs.
decimate_chain_checker_obj = decimate_chain_checker()
DECIMATE_CHAIN_K = 4  # must match C_DECIMATE_CHAIN_K in tb_fmcw_core.vhd

for _tri in (0, 1):
    _chain_cfg = dict(
        ftw_start=_dl_start,
        ftw_slope=_dl_slope,
        chirp_len=_dl_len,
        triangle_en=_tri,
        tdm_en=0,
        # unused: the decimate-chain branch sizes its own two captures from
        # chirp_len / triangle_en. decode() still needs the key.
        capture_samples=0,
        ftw_start_b=0,
        ftw_slope_b=0,
        chirp_len_b=0,
        commit_at=0,
        dechirp_dly=DECHIRP_DLY,
        echo_delay=DECHIRP_ECHO,
        if_sel=0,
        adc_phase=0,
        pack_phase=0,
        decim_sel=0,
    )
    testbench.test("decimate-chain").add_config(
        name="triangle" if _tri else "sawtooth",
        generics=dict(G_TB_CONFIG=encode(_chain_cfg)),
        pre_config=dechirp_checker_obj.pre_config_wrapper(),
        post_check=decimate_chain_checker_obj.post_check_wrapper(
            chirp_len=_dl_len, triangle_en=bool(_tri), k=DECIMATE_CHAIN_K
        ),
    )


# ramp-reset (I5 3.4): the only config with ramp_en and nco_en together, so the
# only one where w_ramp_restart fires. Passthrough then decimated in one run, as decimate-chain.
RAMP_RESET_K = DECIMATE_CHAIN_K  # reused, must match C_DECIMATE_CHAIN_K in the tb

_ramp_cfg = dict(
    ftw_start=_dl_start,
    ftw_slope=_dl_slope,
    chirp_len=_dl_len,
    # Sawtooth only: the counter resets on the period tag, one leg here.
    triangle_en=0,
    tdm_en=0,
    # unused: the ramp-reset branch sizes its own two captures from
    # chirp_len, same as decimate-chain. decode() still needs the key.
    capture_samples=0,
    ftw_start_b=0,
    ftw_slope_b=0,
    chirp_len_b=0,
    commit_at=0,
    dechirp_dly=DECHIRP_DLY,
    echo_delay=DECHIRP_ECHO,
    if_sel=0,
    adc_phase=0,
    pack_phase=0,
    # unused: the ramp-reset branch drives DECIMATE_SEL itself
    # (passthrough then live), same as decimate-chain.
    decim_sel=0,
)
testbench.test("ramp-reset").add_config(
    name="sawtooth",
    generics=dict(G_TB_CONFIG=encode(_ramp_cfg)),
    pre_config=dechirp_checker_obj.pre_config_wrapper(),
    post_check=ramp_reset_post_check(chirp_len=_dl_len, k=RAMP_RESET_K),
)

# ============================================================
# halfband_decimate_tb
# ============================================================
# Standalone cascade at full rate (valid every clock), data + tag bit-exact vs decimate_golden.
# restart-*: restarts at every mod-8 residue; restart-short also packs them at the minimum leg.
hb_checker_obj = halfband_decimate_checker()
hb_tb = lib.entity("halfband_decimate_tb")
for _kind in ("random", "square", "dc", "restart-random", "restart-short"):
    _stim = hb_checker_obj.stimulus(_kind, 4096)
    hb_tb.test("auto").add_config(
        name=_kind,
        generics=dict(G_DATA_WIDTH=16, G_COEFF_WIDTH=16, G_INIT_FILE="HBF_16"),
        pre_config=hb_checker_obj.pre_config_wrapper(_stim),
        post_check=hb_checker_obj.post_check_wrapper(_stim),
    )

# ============================================================
# mixer_dechirp_tb
# ============================================================
mixer_checker_obj = mixer_checker()
mixer_tb = lib.entity("mixer_dechirp_tb")
mixer_test = mixer_tb.test("auto")

MIXER_SWEEP_LEN = 512
_mixer_sweep_len = MIXER_SWEEP_LEN
_mixer_ftw_start, _mixer_ftw_slope = chirp_ftw(TB_BW_HZ, _mixer_sweep_len, TB_FS_HZ)
MIXER_CAPTURE = 4 * MIXER_SWEEP_LEN + 4


def _mixer_config(
    delay,
    target_delay,
    capture=MIXER_CAPTURE,
    triangle_en=False,
    ftw=None,
    delay2=None,
    retune_at=0,
    skip_at=0,
    skip_len=0,
):
    f_start, f_slope, f_len = ftw or (
        _mixer_ftw_start,
        _mixer_ftw_slope,
        _mixer_sweep_len,
    )
    stim_samples = capture + max(delay, delay2 or 0) + skip_len + 20
    stim_cfg = dict(
        ftw_start=f_start,
        ftw_slope=f_slope,
        chirp_len=f_len,
        stim_samples=stim_samples,
        target_delay=target_delay,
        triangle_en=triangle_en,
    )
    tb_cfg = dict(
        delay=delay,
        capture_samples=capture,
        delay2=delay if delay2 is None else delay2,
        retune_at=retune_at,
        skip_at=skip_at,
        skip_len=skip_len,
    )
    return stim_cfg, tb_cfg


# --- chirp: positive residual, mid-range delay ---
_sc, _tc = _mixer_config(delay=10, target_delay=170)
mixer_test.add_config(
    name="chirp",
    generics=dict(G_TB_CONFIG=encode(_tc)),
    pre_config=mixer_checker_obj.pre_config_wrapper(stim_cfg=_sc, delay=10),
    post_check=mixer_checker_obj.post_check_wrapper(
        stim_cfg=_sc,
        delay=10,
        capture_samples=MIXER_CAPTURE,
        fs_hz=TB_FS_HZ,
        bw_hz=TB_BW_HZ,
    ),
)

# --- zero-delay: minimum latency, delay_line index-0 path ---
_sc, _tc = _mixer_config(delay=0, target_delay=50)
mixer_test.add_config(
    name="zero-delay",
    generics=dict(G_TB_CONFIG=encode(_tc)),
    pre_config=mixer_checker_obj.pre_config_wrapper(stim_cfg=_sc, delay=0),
    post_check=mixer_checker_obj.post_check_wrapper(
        stim_cfg=_sc,
        delay=0,
        capture_samples=MIXER_CAPTURE,
        fs_hz=TB_FS_HZ,
        bw_hz=TB_BW_HZ,
    ),
)

# --- negative residual: target closer than the delay compensation ---
_sc, _tc = _mixer_config(delay=60, target_delay=5)
mixer_test.add_config(
    name="negative-residual",
    generics=dict(G_TB_CONFIG=encode(_tc)),
    pre_config=mixer_checker_obj.pre_config_wrapper(stim_cfg=_sc, delay=60),
    post_check=mixer_checker_obj.post_check_wrapper(
        stim_cfg=_sc,
        delay=60,
        capture_samples=MIXER_CAPTURE,
        fs_hz=TB_FS_HZ,
        bw_hz=TB_BW_HZ,
    ),
)

# --- triangle chirp replica ---
_sc, _tc = _mixer_config(delay=10, target_delay=80, triangle_en=True)
mixer_test.add_config(
    name="triangle",
    generics=dict(G_TB_CONFIG=encode(_tc)),
    pre_config=mixer_checker_obj.pre_config_wrapper(stim_cfg=_sc, delay=10),
    post_check=mixer_checker_obj.post_check_wrapper(
        stim_cfg=_sc,
        delay=10,
        capture_samples=MIXER_CAPTURE,
        fs_hz=TB_FS_HZ,
        bw_hz=TB_BW_HZ,
    ),
)

# --- rx-saturation: full-scale-negative Rx samples exercise the conj
#     sign-extension in mixer_dechirp (fails if that widening is reverted) ---
_sc, _tc = _mixer_config(delay=10, target_delay=170)
_sc["saturate_rx"] = (100, 517, 1000, 1500, 2000)
mixer_test.add_config(
    name="rx-saturation",
    generics=dict(G_TB_CONFIG=encode(_tc)),
    pre_config=mixer_checker_obj.pre_config_wrapper(stim_cfg=_sc, delay=10),
    post_check=mixer_checker_obj.post_check_wrapper(
        stim_cfg=_sc,
        delay=10,
        capture_samples=MIXER_CAPTURE,
        fs_hz=TB_FS_HZ,
        bw_hz=TB_BW_HZ,
    ),
)

# --- max-delay: delay_line top index / power-of-two sizing (DL3) ---
_sc, _tc = _mixer_config(delay=255, target_delay=300)
mixer_test.add_config(
    name="max-delay",
    generics=dict(G_TB_CONFIG=encode(_tc)),
    pre_config=mixer_checker_obj.pre_config_wrapper(stim_cfg=_sc, delay=255),
    post_check=mixer_checker_obj.post_check_wrapper(
        stim_cfg=_sc,
        delay=255,
        capture_samples=MIXER_CAPTURE,
        fs_hz=TB_FS_HZ,
        bw_hz=TB_BW_HZ,
    ),
)

# --- overflow: TX*conj(RX) driven past +/-2**30 so the Q15 reduction must
#     clamp, not wrap. Forced sample pairs line up at golden offset delay+2=12;
#     covers +re / -re / +im / -im clamp. Fails if q15_sat() is reverted. ---
_sc, _tc = _mixer_config(delay=10, target_delay=170)
_OFS = 10 + 2
_sc["force_tx"] = (
    (200, 23170, 23170),
    (800, 23170, 23170),  # pr -> +clamp
    (500, -23170, -23170),
    (1100, -23170, -23170),  # pr -> -clamp
    (300, 23170, -23170),
    (900, 23170, -23170),  # pi -> -clamp
    (600, 23170, 23170),  # pi -> +clamp (rx im neg)
)
_sc["force_rx"] = (
    (200 + _OFS, 32767, 32767),
    (800 + _OFS, 32767, 32767),
    (500 + _OFS, 32767, 32767),
    (1100 + _OFS, 32767, 32767),
    (300 + _OFS, 32767, 32767),
    (900 + _OFS, 32767, 32767),
    (600 + _OFS, 32767, -32768),
)
mixer_test.add_config(
    name="overflow",
    generics=dict(G_TB_CONFIG=encode(_tc)),
    pre_config=mixer_checker_obj.pre_config_wrapper(stim_cfg=_sc, delay=10),
    post_check=mixer_checker_obj.post_check_wrapper(
        stim_cfg=_sc,
        delay=10,
        capture_samples=MIXER_CAPTURE,
        fs_hz=TB_FS_HZ,
        bw_hz=TB_BW_HZ,
    ),
)

# --- delay-retune: DECHIRP_DLY rewritten mid-capture (the tune-by-eye path).
#     Output is golden(delay) then golden(delay2) with no valid drop. ---
_RETUNE_AT = MIXER_CAPTURE // 2
_sc, _tc = _mixer_config(delay=10, target_delay=170, delay2=120, retune_at=_RETUNE_AT)
mixer_test.add_config(
    name="delay-retune",
    generics=dict(G_TB_CONFIG=encode(_tc)),
    pre_config=mixer_checker_obj.pre_config_wrapper(stim_cfg=_sc, delay=10),
    post_check=mixer_checker_obj.retune_post_check_wrapper(
        stim_cfg=_sc,
        delay=10,
        delay2=120,
        retune_at=_RETUNE_AT,
        capture_samples=MIXER_CAPTURE,
        fs_hz=TB_FS_HZ,
        bw_hz=TB_BW_HZ,
    ),
)

# --- valid-skip: i_rx_data_valid held low mid-capture while TX valid + the
#     stimulus file keep flowing. Output = golden with one contiguous hole,
#     no permanent slip. ---
_SKIP_AT, _SKIP_LEN = MIXER_CAPTURE // 2, 40
_sc, _tc = _mixer_config(
    delay=10, target_delay=170, skip_at=_SKIP_AT, skip_len=_SKIP_LEN
)
mixer_test.add_config(
    name="valid-skip",
    generics=dict(G_TB_CONFIG=encode(_tc)),
    pre_config=mixer_checker_obj.pre_config_wrapper(stim_cfg=_sc, delay=10),
    post_check=mixer_checker_obj.skip_post_check_wrapper(
        stim_cfg=_sc,
        delay=10,
        skip_at=_SKIP_AT,
        skip_len=_SKIP_LEN,
        capture_samples=MIXER_CAPTURE,
        fs_hz=TB_FS_HZ,
        bw_hz=TB_BW_HZ,
    ),
)

# --- strobe-drop: valid suppressed mid-capture, output must match gap-free ref ---
_sc, _tc = _mixer_config(delay=10, target_delay=170)
mixer_tb.test("strobe-drop").add_config(
    name="sawtooth",
    generics=dict(G_TB_CONFIG=encode(_tc)),
    pre_config=mixer_checker_obj.pre_config_wrapper(stim_cfg=_sc, delay=10),
    post_check=mixer_checker_obj.post_check_wrapper(
        stim_cfg=_sc,
        delay=10,
        capture_samples=MIXER_CAPTURE,
        fs_hz=TB_FS_HZ,
        bw_hz=TB_BW_HZ,
    ),
)

# ============================================================
VU.add_compile_option("modelsim.vcom_flags", ["+acc=npr", '+cover="sbcef'])
# ============================================================

# Synthesize or simulate
if args.synth:
    print(f"--- Starting Vivado Synthesis for entity: {args.synth} ---")
    root = Path(__file__).parent.resolve()
    project_name = "vivado"
    if (root / project_name).exists():
        rmtree(root / project_name)
    # Path to TCL script
    tcl_script = (
        Path(__file__).parent / ".." / "scripts" / "tcl" / "generate_project.tcl"
    )
    try:
        run_vivado(
            tcl_file_name=str(tcl_script),
            tcl_args=[root, project_name, args.synth, src_dir, not (args.batch)],
            vivado_path=None,  # Uses default 'vivado' command
        )
        print("--- Synthesis Complete! ---")
    except Exception as e:
        print(f"Synthesis failed: {e}")
        sys.exit(1)
else:
    VU.main()
