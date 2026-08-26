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
    )

    test.add_config(
        name=name,
        generics=dict(G_TB_CONFIG=encode(config)),
        pre_config=nco_checker_obj.pre_config_wrapper(),
        post_check=nco_checker_obj.post_check_wrapper(a_cfg=config, a_fs_hz=TB_FS_HZ),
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
