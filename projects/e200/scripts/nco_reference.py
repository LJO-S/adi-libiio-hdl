"""Bit-true DDS model for fmcw_core's NCO - HDL test infrastructure only.

This is NOT part of the radar application (src/python). It exists purely to
generate/check VUnit reference vectors for tb_fmcw_core

Formulas: docs/AntSDR_Phase4_Chirp_NCO_TX_Guide.md Section 4 (the NCO spec)
and Section 4.6 (the "replicate, don't fix" list this file exists to cover).

nco_reference is NOT dsp.generate_chirp in fixed point. generate_chirp says
what a chirp IS (the golden model). nco_reference has to independently
reproduce the fabric's specific imperfections (4.6, category 4) and is then
checked *against* generate_chirp to prove those imperfections stay small.
Whatever this module produces also becomes the VUnit reference file (guide
Section 7, check 1) the VHDL is graded against bit-for-bit - so match
chirp_generator.vhd / chirp_dds.vhd exactly, don't approximate.
"""

from pathlib import Path
import sys

import numpy as np

# antsdr-fmcw-radar/src/python - same cross-repo import run.py already uses
# for fabric_regs.chirp_ftw.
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

from common.config import RadarConfig
from common.fabric_regs import chirp_ftw

U32_MASK = 0xFFFFFFFF
LUT_ADDR_BITS = 12  # quarter-wave LUT: 4096 entries (guide 4.4)
LUT_OUT_BITS = 16  # full-scale 16-bit DAC word (guide 4.4)


def dds_lut_table(
    a_addr_bits: int = LUT_ADDR_BITS, a_out_bits: int = LUT_OUT_BITS
) -> np.ndarray:
    """
    Quarter-wave sine ROM, bit-true to dds_lut.vhd (guide 4.6, category 4).

    N = 2**a_addr_bits entries covering the first quadrant, sin(i * (pi/2) / N)
    for i in [0, N).

    TODO:
      - floor(), not round(): entry i = floor(sin(i*pi/2/N) * (2**(a_out_bits-1) - 1)).
        The guide notes the peak entries saturate at 2**(a_out_bits-1) - 2
        (32766 at 16 bits) rather than reaching full scale - that's floor()
        never hitting 1.0 until several entries in a row round down to the
        same ceiling. Reproduce that saturation, don't round past it.
      - Return an integer dtype (e.g. np.int32) sized for a_out_bits.

    This is also the function guide Section 8 wants generating
    src/nco/dds/dds_lut.txt / dds_init.txt (see tb_fmcw_core's
    G_DDS_INIT_FILE) - once this works, add a __main__ entry point here that
    writes it, so the ROM and the reference vectors below can never drift
    apart.
    """
    n_points = 1 << a_addr_bits  # 2**a_addr_bits
    phase = np.linspace(0, np.pi / 2, n_points, endpoint=False)
    lut = np.floor(np.sin(phase) * (2 ** (a_out_bits - 1) - 1))
    return lut.astype(np.int32)


def _lut_lookup(a_phase: np.ndarray, a_lut: np.ndarray, a_addr_bits: int) -> np.ndarray:
    """sin(phase) via the quadrant-folded quarter-wave LUT (guide 4.4/4.6).

    `a_phase` is an array of uint32 phase words (2**32 = one full turn).

    TODO, all bit-true, none of it "close enough":
      - top 2 bits of `a_phase` select the quadrant (0..3).
      - the next `a_addr_bits` bits (i.e. bits below the quadrant, truncated -
        no rounding) are the raw index `idx` into the quarter-wave table.
      - ODD quadrants (1, 3) mirror the index:
            addr = (2**a_addr_bits) - 1 - idx
        NOT `2**a_addr_bits - idx`. That specific off-by-one is in the real
        RTL (guide 4.6) and is worth ~-74 dBc - a "corrected" fold will
        never bit-match the fabric.
      - quadrants 2 and 3 (top bit of `a_phase` set) negate the looked-up
        value.
    """
    quadrant = (a_phase >> 30) & 0x3
    idx = (a_phase >> (30 - a_addr_bits)) & ((1 << a_addr_bits) - 1)

    odd_quadrant = (quadrant & 1) == 1
    addr = np.where(odd_quadrant, (1 << a_addr_bits) - 1 - idx, idx)

    value = a_lut[addr]

    negate = quadrant >= 2
    return np.where(negate, -value, value)


def dump_lut(
    a_output_dir: str,
    a_addr_bits: int = LUT_ADDR_BITS,
    a_out_bits: int = LUT_OUT_BITS,
    a_filename: str = "dds_init.txt",
) -> None:
    """Write the DDS quarter-wave ROM as a VHDL-textio-readable init file
    (guide 8(a); tb_fmcw_core's G_DDS_INIT_FILE, default "dds_init.txt").

    One line per entry, a_out_bits-wide two's-complement bit string (no
    prefix, no separator) - matches dds_lut.vhd's `read(v_line, v_slv)`.
    Entries are all non-negative (dds_lut_table only covers the first
    quadrant), so this is just plain binary, but masked/formatted as
    two's complement for consistency should that ever change.

    Callable directly from run.py's pre_config so each VUnit config gets
    its own copy dropped into its own sim output_path.
    """
    lut = dds_lut_table(a_addr_bits, a_out_bits)
    mask = (1 << a_out_bits) - 1
    output_path = Path(a_output_dir) / a_filename
    output_path.parent.mkdir(parents=True, exist_ok=True)
    with open(output_path, "w") as f:
        for val in lut:
            f.write(format(int(val) & mask, f"0{a_out_bits}b") + "\n")


def nco_reference(a_cfg: RadarConfig, a_n: int) -> np.ndarray:
    """Bit-true NCO output: a_n complex samples, I = cos(p), Q = sin(p) (4.4).

    Convention matches dsp.generate_chirp (`I + jQ = e^{jp}`), but the
    accumulator is fixed-point and the amplitude is full-scale 16-bit (NOT
    normalized to +-1) - see guide 4.4 on matching sdr.py's `2**15-1` DMA
    scaling.

    TODO - sample-by-sample integer accumulator, mirroring
    chirp_generator.vhd + chirp_dds.vhd's actual register timing (not just
    their end state - a period/leg boundary event must land on the same
    sample here as in the RTL):

        ftw_start, ftw_slope, sweep_len = chirp_ftw(a_cfg.CHIRP_BW_HZ,
                                                      a_cfg.CHIRP_DUR_S, a_cfg.FS)
        lut = dds_lut_table()

        r_phase = 0
        r_ftw = ftw_start
        r_slope = ftw_slope
        in_2nd_leg = False       # chirp_generator.vhd's r_triangle_2nd_half
        ftw_hold = False         # one-update apex hold, guide 4.1
        leg_sample = 0

        for k in range(a_n):
            # emit I, Q from r_phase (via _lut_lookup, phase and phase+2**30)
            # BEFORE advancing - phase[k] is the value AT sample k (guide's
            # "two grids" point in 4.1).

            r_phase = (r_phase + r_ftw) & U32_MASK
            if ftw_hold:
                ftw_hold = False               # apex used twice, don't advance ftw
            else:
                r_ftw = (r_ftw + r_slope) & U32_MASK

            leg_sample += 1
            if leg_sample >= sweep_len:
                leg_sample = 0
                if a_cfg.TRIANGLE_EN and not in_2nd_leg:
                    in_2nd_leg = True
                    r_slope = (-r_slope) & U32_MASK
                    ftw_hold = True             # hold on the NEXT update
                else:
                    in_2nd_leg = False
                    r_phase = 0                 # period boundary: phase resets
                    r_ftw = ftw_start            # (guide 4.1)
                    r_slope = ftw_slope

    Cross-check the boundary timing against chirp_generator.vhd's
    p_main process (../src/nco/chirp_generator.vhd) - in particular whether
    the hold/negate happens on the same cycle the sample counter wraps, or
    one cycle later, since that's exactly the kind of off-by-one guide 4.1
    warns about.
    """
    ftw_start, ftw_slope, sweep_len = chirp_ftw(
        a_cfg.CHIRP_BW_HZ, a_cfg.CHIRP_DUR_S, a_cfg.FS
    )
    return _accumulate_samples(ftw_start, ftw_slope, sweep_len, a_cfg.TRIANGLE_EN, a_n)


def _accumulate_samples(
    a_ftw_start: int,
    a_ftw_slope: int,
    a_sweep_len: int,
    a_triangle_en: bool,
    a_n: int,
) -> np.ndarray:
    """The sample-by-sample accumulator behind `nco_reference`, taking raw
    FTW_START/FTW_SLOPE/SWEEP_LEN register values directly instead of a
    RadarConfig.

    Split out so the VUnit "auto" test's post_check can regenerate the same
    bit-true sequence from the raw values it wrote over AXI (run.py's
    synthetic config dict), without going through chirp_ftw - that test
    isn't driven by a RadarConfig at all.
    """
    lut = dds_lut_table()

    r_phase = 0
    r_ftw = a_ftw_start
    r_slope = a_ftw_slope
    in_2nd_leg = False
    ftw_hold = False
    leg_sample = 0

    phase = np.empty(a_n, dtype=np.int64)

    for k in range(a_n):
        phase[k] = r_phase

        r_phase = (r_phase + r_ftw) & U32_MASK
        if ftw_hold:
            ftw_hold = False
        else:
            r_ftw = (r_ftw + r_slope) & U32_MASK

        leg_sample += 1
        if leg_sample >= a_sweep_len:
            leg_sample = 0
            if a_triangle_en and not in_2nd_leg:
                in_2nd_leg = True
                r_slope = (-r_slope) & U32_MASK
                ftw_hold = True
            else:
                in_2nd_leg = False
                r_phase = 0
                r_ftw = a_ftw_start
                r_slope = a_ftw_slope

    i_samples = _lut_lookup((phase + (1 << 30)) & U32_MASK, lut, LUT_ADDR_BITS)
    q_samples = _lut_lookup(phase, lut, LUT_ADDR_BITS)
    return i_samples.astype(np.float64) + 1j * q_samples.astype(np.float64)


def _from_bin(a_bits: str) -> int:
    """Signed two's-complement int from a VHDL std_logic_vector bit string."""
    val = int(a_bits, 2)
    width = len(a_bits)
    return val - (1 << width) if val & (1 << (width - 1)) else val


class nco_checker:
    """VUnit pre_config/post_check for tb_fmcw_core's "auto" test (test/run.py).

    pre_config drops the DDS ROM into the config's own sim output_path
    (tb_fmcw_core.vhd's G_DDS_INIT_FILE). post_check re-derives the same
    bit-true I/Q sequence from the raw FTW_START/FTW_SLOPE/SWEEP_LEN/
    TRIANGLE_EN the test wrote over AXI (run.py's config dict - these are
    synthetic register values, not a RadarConfig, hence _accumulate_samples
    rather than nco_reference) and compares it bit-exact against
    output_data.txt, which the testbench fills in with one "<I bits> <Q
    bits>" line per sample as it captures o_dac_data_0/o_dac_data_1.
    """

    def pre_config_wrapper(self):
        def pre_config(output_path: str) -> bool:
            dump_lut(a_output_dir=output_path)
            return True

        return pre_config

    def post_check_wrapper(self, a_cfg: dict):
        def post_check(output_path: str) -> bool:
            ref = _accumulate_samples(
                a_cfg["ftw_start"],
                a_cfg["ftw_slope"],
                a_cfg["chirp_len"],
                bool(a_cfg["triangle_en"]),
                a_cfg["capture_samples"],
            )

            output_file = Path(output_path) / "output_data.txt"
            passed = True
            k = -1
            with open(output_file) as f:
                for k, line in enumerate(f):
                    re_bits, im_bits = line.split()
                    actual = complex(_from_bin(re_bits), _from_bin(im_bits))
                    if actual != ref[k]:
                        print(f"Mismatch at sample {k}: actual={actual} ref={ref[k]}")
                        passed = False

            if k + 1 != a_cfg["capture_samples"]:
                print(
                    f"Sample count mismatch: captured {k + 1}, "
                    f"expected {a_cfg['capture_samples']}"
                )
                passed = False
            return passed

        return post_check


if __name__ == "__main__":
    # guide Section 8(a): nco_reference vs dsp.generate_chirp, spectral error
    # below ~-70 dBc - only meaningful once the 4.6 "fix" items (HDL side)
    # are in, otherwise it quietly absorbs the half-sample bias etc.
    from common.dsp import generate_chirp

    cfg = RadarConfig()
    n = round(cfg.CHIRP_DUR_S * cfg.FS)
    ref = nco_reference(cfg, n)
    gold = generate_chirp(cfg) * (2**15 - 1)
    err_db = 20 * np.log10(np.max(np.abs(ref - gold)) / (2**15 - 1) + 1e-30)
    print(f"peak error vs golden model: {err_db:.1f} dB")
