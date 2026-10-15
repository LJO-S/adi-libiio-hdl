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
from decimate_reference import dump_coeffs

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

    This is also the function guide Section 8 wants generating
    src/nco/dds/dds_init.txt (see tb_fmcw_core's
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

    Cross-check the boundary timing against chirp_generator.vhd's
    p_main process (../src/nco/chirp_generator.vhd) - in particular whether
    the hold/negate happens on the same cycle the sample counter wraps, or
    one cycle later, since that's exactly the kind of off-by-one guide 4.1
    warns about.
    """
    # Same encoding as fabric_regs.register_image.
    sweep_len = a_cfg.SWEEP_LEN
    ftw_start, ftw_slope = chirp_ftw(a_cfg.CHIRP_BW_HZ, sweep_len, a_cfg.FS)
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
        if leg_sample == a_sweep_len - 1 and a_triangle_en and not in_2nd_leg:
            ftw_hold = True
        if leg_sample >= a_sweep_len:
            leg_sample = 0
            if a_triangle_en and not in_2nd_leg:
                in_2nd_leg = True
                r_slope = (-r_slope) & U32_MASK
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
            dump_coeffs(a_output_dir=output_path)
            return True

        return pre_config

    @staticmethod
    def _inst_freq_hz(a_iq: np.ndarray, a_fs_hz: float) -> np.ndarray:
        """Instantaneous frequency (Hz) via unwrapped-phase difference.

        One shorter than a_iq (np.diff) - same convention as
        common/dsp.py's inst_freq, kept independent here since this is
        bit-true fixed-point NCO output, not the float golden model.
        """
        phase = np.unwrap(np.angle(a_iq))
        return np.diff(phase) / (2 * np.pi) * a_fs_hz

    def _plot_freq_vs_time(
        self,
        a_actual: np.ndarray,
        a_ref: np.ndarray,
        a_fs_hz: float,
        a_triangle_en: bool,
        output_path: str,
    ) -> None:
        import matplotlib

        matplotlib.use("Agg")
        import matplotlib.pyplot as plt

        n = min(len(a_actual), len(a_ref))
        t_us = np.arange(n - 1) / a_fs_hz * 1e6

        fig, ax = plt.subplots(figsize=(10, 5))
        ax.plot(
            t_us,
            self._inst_freq_hz(a_ref[:n], a_fs_hz) / 1e6,
            label="reference (bit-true model)",
            lw=2,
            alpha=0.5,
        )
        ax.plot(
            t_us,
            self._inst_freq_hz(a_actual[:n], a_fs_hz) / 1e6,
            label="actual (captured)",
            lw=1,
            ls="--",
        )
        ax.set_xlabel("time (us)")
        ax.set_ylabel("instantaneous frequency (MHz)")
        ax.set_title(
            f"NCO instantaneous frequency vs time (triangle_en={a_triangle_en})"
        )
        ax.legend()
        ax.grid(True, alpha=0.3)
        fig.tight_layout()
        fig.savefig(Path(output_path) / "freq_vs_time.png", dpi=150)
        plt.close(fig)

    def _check_against_ref(
        self,
        ref: np.ndarray,
        output_path: str,
        expected_count: int,
        a_fs_hz: float,
        triangle_en: bool,
    ) -> bool:
        """Compare output_data.txt bit-for-bit against `ref`, check the sample
        count, and (when a_fs_hz is given) drop the freq-vs-time plot.
        """
        output_file = Path(output_path) / "output_data.txt"
        passed = True
        actual_samples = []
        k = -1
        with open(output_file) as f:
            for k, line in enumerate(f):
                # "<I bits> <Q bits>" with an optional 3rd o_dma_sync column
                # (period-framing tests) that this comparison ignores.
                parts = line.split()
                re_bits, im_bits = parts[0], parts[1]
                actual = complex(_from_bin(re_bits), _from_bin(im_bits))
                actual_samples.append(actual)
                if actual != ref[k]:
                    print(f"Mismatch at sample {k}: actual={actual} ref={ref[k]}")
                    passed = False

        if k + 1 != expected_count:
            print(
                f"Sample count mismatch: captured {k + 1}, "
                f"expected {expected_count}"
            )
            passed = False

        if a_fs_hz is not None and len(actual_samples) > 1:
            self._plot_freq_vs_time(
                np.array(actual_samples),
                ref,
                a_fs_hz,
                triangle_en,
                output_path,
            )

        return passed

    @staticmethod
    def _check_tx_sel(
        output_path: str, a_chirp_len: int, a_tdm_en: bool, a_triangle_en: bool = False
    ) -> bool:
        """4th column o_tx_sel: antenna (A = 0, B = 1) in TDM, else 0. Capture starts on A."""
        antenna_len = a_chirp_len * (2 if a_triangle_en else 1)
        passed = True
        with open(Path(output_path) / "output_data.txt") as f:
            for k, line in enumerate(f):
                actual = int(line.split()[3])
                expected = (k // antenna_len) % 2 if a_tdm_en else 0
                if actual != expected:
                    print(f"tx_sel mismatch at sample {k}: actual={actual} expected={expected}")
                    passed = False
        return passed

    def post_check_wrapper(self, a_cfg: dict, a_fs_hz: float = None):
        def post_check(output_path: str) -> bool:
            ref = _accumulate_samples(
                a_cfg["ftw_start"],
                a_cfg["ftw_slope"],
                a_cfg["chirp_len"],
                bool(a_cfg["triangle_en"]),
                a_cfg["capture_samples"],
            )
            data_ok = self._check_against_ref(
                ref,
                output_path,
                a_cfg["capture_samples"],
                a_fs_hz,
                bool(a_cfg["triangle_en"]),
            )
            return self._check_tx_sel(output_path, a_cfg["chirp_len"], False) and data_ok

        return post_check

    def commit_post_check_wrapper(
        self,
        a_cfg_a: dict,
        a_cfg_b: dict,
        a_commit_k: int,
        a_fs_hz: float = None,
    ):
        """post_check for tb_fmcw_core's "commit-atomicity" test (guide 3.1).

        A sawtooth reconfigure committed mid-run lands atomically at the next
        period boundary: phase resets to 0 and r_ftw reloads FTW_START, so the
        expected sequence is set A up to sample `a_commit_k` (a multiple of set
        A's chirp_len) and set B from there on. Both halves are just
        `_accumulate_samples` - no new model. Sawtooth only; triangle's leg
        handshake makes the landing point harder to pin.
        """

        def post_check(output_path: str) -> bool:
            n = a_cfg_a["capture_samples"]
            k = a_commit_k
            ref_a = _accumulate_samples(
                a_cfg_a["ftw_start"],
                a_cfg_a["ftw_slope"],
                a_cfg_a["chirp_len"],
                False,
                k,
            )
            ref_b = _accumulate_samples(
                a_cfg_b["ftw_start"],
                a_cfg_b["ftw_slope"],
                a_cfg_b["chirp_len"],
                False,
                n - k,
            )
            ref = np.concatenate([ref_a, ref_b])
            return self._check_against_ref(ref, output_path, n, a_fs_hz, False)

        return post_check

    def framing_post_check_wrapper(
        self,
        a_cfg: dict,
        a_fs_hz: float = None,
        a_expect_offset: int = None,
    ):
        """post_check for tb_fmcw_core's "period-framing" test (guide check 2).

        Verifies the NCO samples bit-exact (same as the auto test) AND the
        o_dma_sync column: with CTRL_SYNC_SRC set, o_dma_sync carries
        chirp_generator's new_period marker, so there must be exactly one
        marker per sawtooth period, uniformly spaced by chirp_len, with the
        first marker inside the first period. The absolute phase offset is
        printed; if a_expect_offset is given it is also pinned.

        fmcw_core STRETCHES o_dma_sync (the pending new_period flag is held
        until 2 o_adc_valid strobes have passed, so the sync overlaps a full
        cpack 2-sample beat whatever the pack phase), so one period shows up
        here as a RUN of consecutive '1' lines, not a single one. The framing
        check therefore runs on the run STARTS (rising edges), not on every
        '1'.
        """

        def post_check(output_path: str) -> bool:
            n = a_cfg["capture_samples"]
            triangle_en = bool(a_cfg["triangle_en"])
            tdm_en = bool(a_cfg["tdm_en"])
            # TDM: B repeats A, data = non-TDM waveform
            period = a_cfg["chirp_len"] * (2 if triangle_en else 1) * (2 if tdm_en else 1)
            ref = _accumulate_samples(
                a_cfg["ftw_start"], a_cfg["ftw_slope"], a_cfg["chirp_len"], triangle_en, n
            )
            data_ok = self._check_against_ref(ref, output_path, n, a_fs_hz, triangle_en)
            data_ok = (
                self._check_tx_sel(output_path, a_cfg["chirp_len"], tdm_en, triangle_en)
                and data_ok
            )

            sync = []
            with open(Path(output_path) / "output_data.txt") as f:
                for line in f:
                    parts = line.split()
                    sync.append(parts[2] if len(parts) > 2 else "")
            # Collapse each run of consecutive '1' lines to its first index.
            # Line 0 counts as a run start: the capture is armed on the chirp
            # boundary itself, so there is no earlier run it could belong to.
            runs = []  # (start_index, run_length)
            for i, s in enumerate(sync):
                if s != "1":
                    continue
                if runs and i == runs[-1][0] + runs[-1][1]:
                    runs[-1] = (runs[-1][0], runs[-1][1] + 1)
                else:
                    runs.append((i, 1))
            starts = [start for start, _ in runs]
            print(f"o_dma_sync runs ({len(runs)}) (start, len): {runs}")

            framing_ok = True
            if not starts:
                print("o_dma_sync never asserted")
                framing_ok = False
            else:
                expected = list(range(starts[0], n, period))
                print(f"  period={period} n={n} first={starts[0]} expected={expected}")
                if starts[0] >= period:
                    print(f"leading o_dma_sync marker missing (first at {starts[0]})")
                    framing_ok = False
                if starts != expected:
                    print(f"o_dma_sync framing drift: {starts} != {expected}")
                    framing_ok = False
                if a_expect_offset is not None and starts[0] != a_expect_offset:
                    print(
                        f"o_dma_sync phase offset {starts[0]} != expected "
                        f"{a_expect_offset}"
                    )
                    framing_ok = False

            return data_ok and framing_ok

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
