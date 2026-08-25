"""Bit-true DDS model for fmcw_core's NCO - HDL test infrastructure only.

This is NOT part of the radar application (src/python). It exists purely to
generate/check VUnit reference vectors for tb_fmcw_core, and is colocated
with run.py for that reason. It reaches into src/python only to reuse two
things that must not drift from the golden model: dsp.generate_chirp (guide
Rule 1: "the golden model is the law") and fabric_regs.chirp_ftw (so the FTW
values checked here are the exact ones run.py writes into the DUT).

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
sys.path.append(str((Path(__file__).parent / ".." / ".." / ".." / ".." / ".." / ".." / "src" / "python").resolve()))

from common.config import RadarConfig
from common.fabric_regs import chirp_ftw

U32_MASK = 0xFFFFFFFF
LUT_ADDR_BITS = 12  # quarter-wave LUT: 4096 entries (guide 4.4)
LUT_OUT_BITS = 16  # full-scale 16-bit DAC word (guide 4.4)


def dds_lut_table(addr_bits: int = LUT_ADDR_BITS, out_bits: int = LUT_OUT_BITS) -> np.ndarray:
    """Quarter-wave sine ROM, bit-true to dds_lut.vhd (guide 4.6, category 4).

    N = 2**addr_bits entries covering the first quadrant, sin(i * (pi/2) / N)
    for i in [0, N).

    TODO:
      - floor(), not round(): entry i = floor(sin(i*pi/2/N) * (2**(out_bits-1) - 1)).
        The guide notes the peak entries saturate at 2**(out_bits-1) - 2
        (32766 at 16 bits) rather than reaching full scale - that's floor()
        never hitting 1.0 until several entries in a row round down to the
        same ceiling. Reproduce that saturation, don't round past it.
      - Return an integer dtype (e.g. np.int32) sized for out_bits.

    This is also the function guide Section 8 wants generating
    src/nco/dds/dds_lut.txt / dds_init.txt (see tb_fmcw_core's
    G_DDS_INIT_FILE) - once this works, add a __main__ entry point here that
    writes it, so the ROM and the reference vectors below can never drift
    apart.
    """
    raise NotImplementedError


def _lut_lookup(phase: np.ndarray, lut: np.ndarray, addr_bits: int) -> np.ndarray:
    """sin(phase) via the quadrant-folded quarter-wave LUT (guide 4.4/4.6).

    `phase` is an array of uint32 phase words (2**32 = one full turn).

    TODO, all bit-true, none of it "close enough":
      - top 2 bits of `phase` select the quadrant (0..3).
      - the next `addr_bits` bits (i.e. bits below the quadrant, truncated -
        no rounding) are the raw index `idx` into the quarter-wave table.
      - ODD quadrants (1, 3) mirror the index:
            addr = (2**addr_bits) - 1 - idx
        NOT `2**addr_bits - idx`. That specific off-by-one is in the real
        RTL (guide 4.6) and is worth ~-74 dBc - a "corrected" fold will
        never bit-match the fabric.
      - quadrants 2 and 3 (top bit of `phase` set) negate the looked-up
        value.
    """
    raise NotImplementedError


def nco_reference(cfg: RadarConfig, n: int) -> np.ndarray:
    """Bit-true NCO output: n complex samples, I = cos(p), Q = sin(p) (4.4).

    Convention matches dsp.generate_chirp (`I + jQ = e^{jp}`), but the
    accumulator is fixed-point and the amplitude is full-scale 16-bit (NOT
    normalized to +-1) - see guide 4.4 on matching sdr.py's `2**15-1` DMA
    scaling.

    TODO - sample-by-sample integer accumulator, mirroring
    chirp_generator.vhd + chirp_dds.vhd's actual register timing (not just
    their end state - a period/leg boundary event must land on the same
    sample here as in the RTL):

        ftw_start, ftw_slope, sweep_len = chirp_ftw(cfg.CHIRP_BW_HZ,
                                                      cfg.CHIRP_DUR_S, cfg.FS)
        lut = dds_lut_table()

        r_phase = 0
        r_ftw = ftw_start
        r_slope = ftw_slope
        in_2nd_leg = False       # chirp_generator.vhd's r_triangle_2nd_half
        ftw_hold = False         # one-update apex hold, guide 4.1
        leg_sample = 0

        for k in range(n):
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
                if cfg.TRIANGLE_EN and not in_2nd_leg:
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
    raise NotImplementedError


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
