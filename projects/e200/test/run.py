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
from mixer_reference import mixer_checker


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
# the FTW math below is exercised the same way it will be in the field;
# duration is picked backwards from the desired sweep length instead.
TB_FS_HZ = 56.6e6
TB_BW_HZ = 50e6
TB_SWEEP_LEN = 64

nco_checker_obj = nco_checker()

_base_ftw_start, _base_ftw_slope, _base_sweep_len = chirp_ftw(
    TB_BW_HZ, TB_SWEEP_LEN / TB_FS_HZ, TB_FS_HZ
)

# decode() in the tb reads the set-B / commit_at keys at elaboration time for
# every config, but only the commit-atomicity test uses them. Everything else
# gets these harmless placeholders.
COMMIT_KEYS_UNUSED = dict(ftw_start_b=0, ftw_slope_b=0, chirp_len_b=0, commit_at=0)

BASE_CONFIG = dict(
    ftw_start=_base_ftw_start,
    ftw_slope=_base_ftw_slope,
    chirp_len=_base_sweep_len,
    triangle_en=0,
    capture_samples=8 * _base_sweep_len + 4,
    **COMMIT_KEYS_UNUSED,
)
testbench.set_generic("G_TB_CONFIG", encode(BASE_CONFIG))

# Drop the DDS ROM into each config's sim dir
testbench.set_pre_config(nco_checker_obj.pre_config_wrapper())

for name, triangle_en in [("sawtooth", 0), ("triangle", 1)]:
    ftw_start, ftw_slope, sweep_len = chirp_ftw(
        TB_BW_HZ, TB_SWEEP_LEN / TB_FS_HZ, TB_FS_HZ
    )
    assert sweep_len == TB_SWEEP_LEN

    config = dict(
        ftw_start=ftw_start,
        ftw_slope=ftw_slope,
        chirp_len=sweep_len,
        triangle_en=triangle_en,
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

# strobe-drop (guide check 5): sawtooth NCO run (BASE_CONFIG is exactly that),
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

# commit-atomicity (guide 3.1): start on set A, then mid-run write set B to
# FTW_START/SLOPE/SWEEP_LEN + COMMIT. A sawtooth commit lands exactly at the
# next period boundary k (phase -> 0, r_ftw reloads FTW_START), so the
# reference is A for [0, k) and B for [k, n). B differs in all three fields
# (half the BW, shorter sweep) to exercise the full atomic reload. commit_at
# is early in period 1 so the AXI burst + CDC settle well before k.
_ca_b_start, _ca_b_slope, _ca_b_len = chirp_ftw(TB_BW_HZ / 2, 48 / TB_FS_HZ, TB_FS_HZ)
CA_COMMIT_AT = _base_sweep_len + _base_sweep_len // 4  # 80
CA_K = _base_sweep_len * -(-(CA_COMMIT_AT + 1) // _base_sweep_len)  # 128
CA_CAPTURE = 8 * _base_sweep_len + 4  # 516

commit_cfg = dict(
    ftw_start=_base_ftw_start,
    ftw_slope=_base_ftw_slope,
    chirp_len=_base_sweep_len,
    triangle_en=0,
    capture_samples=CA_CAPTURE,
    ftw_start_b=_ca_b_start,
    ftw_slope_b=_ca_b_slope,
    chirp_len_b=_ca_b_len,
    commit_at=CA_COMMIT_AT,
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

# period-framing (guide check 2): sawtooth NCO run (BASE_CONFIG) with
# CTRL_SYNC_SRC set so o_dma_sync carries chirp_generator's new_period marker.
# The tb logs it as output_data.txt's 3rd column and reads CHIRP_COUNT (0x1C,
# gray-synced) with the NCO frozen at both ends. post_check checks the NCO
# samples bit-exact and one uniformly-spaced o_dma_sync marker per period.
testbench.test("period-framing").add_config(
    name="sawtooth",
    generics=dict(G_TB_CONFIG=encode(BASE_CONFIG)),
    pre_config=nco_checker_obj.pre_config_wrapper(),
    post_check=nco_checker_obj.framing_post_check_wrapper(
        a_cfg=BASE_CONFIG, a_fs_hz=TB_FS_HZ, a_expect_offset=0
    ),
)
# ============================================================
# mixer_dechirp_tb
# ============================================================
mixer_checker_obj = mixer_checker()
mixer_tb = lib.entity("mixer_dechirp_tb")
mixer_test = mixer_tb.test("auto")

MIXER_SWEEP_LEN = 512
_mixer_ftw_start, _mixer_ftw_slope, _mixer_sweep_len = chirp_ftw(
    TB_BW_HZ, MIXER_SWEEP_LEN / TB_FS_HZ, TB_FS_HZ
)
MIXER_CAPTURE = 4 * MIXER_SWEEP_LEN + 4

def _mixer_config(delay, target_delay, capture=MIXER_CAPTURE, triangle_en=False):
    stim_samples = capture + delay + 20
    stim_cfg = dict(
        ftw_start=_mixer_ftw_start,
        ftw_slope=_mixer_ftw_slope,
        chirp_len=_mixer_sweep_len,
        stim_samples=stim_samples,
        target_delay=target_delay,
        triangle_en=triangle_en,
    )
    tb_cfg = dict(delay=delay, capture_samples=capture)
    return stim_cfg, tb_cfg

# --- chirp: positive residual, mid-range delay ---
_sc, _tc = _mixer_config(delay=10, target_delay=170)
mixer_test.add_config(
    name="chirp",
    generics=dict(G_TB_CONFIG=encode(_tc)),
    pre_config=mixer_checker_obj.pre_config_wrapper(stim_cfg=_sc, delay=10),
    post_check=mixer_checker_obj.post_check_wrapper(
        stim_cfg=_sc, delay=10, capture_samples=MIXER_CAPTURE,
        fs_hz=TB_FS_HZ, bw_hz=TB_BW_HZ,
    ),
)

# --- zero-delay: minimum latency, delay_line index-0 path ---
_sc, _tc = _mixer_config(delay=0, target_delay=50)
mixer_test.add_config(
    name="zero-delay",
    generics=dict(G_TB_CONFIG=encode(_tc)),
    pre_config=mixer_checker_obj.pre_config_wrapper(stim_cfg=_sc, delay=0),
    post_check=mixer_checker_obj.post_check_wrapper(
        stim_cfg=_sc, delay=0, capture_samples=MIXER_CAPTURE,
        fs_hz=TB_FS_HZ, bw_hz=TB_BW_HZ,
    ),
)

# --- negative residual: target closer than the delay compensation ---
_sc, _tc = _mixer_config(delay=60, target_delay=5)
mixer_test.add_config(
    name="negative-residual",
    generics=dict(G_TB_CONFIG=encode(_tc)),
    pre_config=mixer_checker_obj.pre_config_wrapper(stim_cfg=_sc, delay=60),
    post_check=mixer_checker_obj.post_check_wrapper(
        stim_cfg=_sc, delay=60, capture_samples=MIXER_CAPTURE,
        fs_hz=TB_FS_HZ, bw_hz=TB_BW_HZ,
    ),
)

# --- triangle chirp replica ---
_sc, _tc = _mixer_config(delay=10, target_delay=80, triangle_en=True)
mixer_test.add_config(
    name="triangle",
    generics=dict(G_TB_CONFIG=encode(_tc)),
    pre_config=mixer_checker_obj.pre_config_wrapper(stim_cfg=_sc, delay=10),
    post_check=mixer_checker_obj.post_check_wrapper(
        stim_cfg=_sc, delay=10, capture_samples=MIXER_CAPTURE,
        fs_hz=TB_FS_HZ, bw_hz=TB_BW_HZ,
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
        stim_cfg=_sc, delay=10, capture_samples=MIXER_CAPTURE,
        fs_hz=TB_FS_HZ, bw_hz=TB_BW_HZ,
    ),
)

# --- strobe-drop: valid suppressed mid-capture, output must match gap-free ref ---
_sc, _tc = _mixer_config(delay=10, target_delay=170)
mixer_tb.test("strobe-drop").add_config(
    name="sawtooth",
    generics=dict(G_TB_CONFIG=encode(_tc)),
    pre_config=mixer_checker_obj.pre_config_wrapper(stim_cfg=_sc, delay=10),
    post_check=mixer_checker_obj.post_check_wrapper(
        stim_cfg=_sc, delay=10, capture_samples=MIXER_CAPTURE,
        fs_hz=TB_FS_HZ, bw_hz=TB_BW_HZ,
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
