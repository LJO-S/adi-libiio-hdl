"""Bit-true golden model for mixer_dechirp.vhd - HDL test infrastructure only.

Matches the RTL: delay_line(TX, D) -> complex_mult(delayed_TX, conj(RX)) ->
Q15 reduction (product bits [30:15], saturated to int16).

The delay_line advances on i_data_valid. With valid-every-clock stimulus (as
tb_mixer_dechirp uses) a delay of D means D samples, plus DELAY_OVERHEAD = 2
valid-samples of pipeline (1 shift-in + 1 output register): delayed_TX[m] =
TX[m - D - OVERHEAD]. The mixer's output latency only shifts when the IF stream
starts, not the TX-vs-RX alignment, so the checker (which starts from the first
captured sample) is unaffected.
"""

from pathlib import Path
import numpy as np
from nco_reference import _accumulate_samples, dump_lut
from decimate_reference import dump_coeffs

DELAY_OVERHEAD = 2
DATA_WIDTH = 16
INT16_MIN = -(1 << (DATA_WIDTH - 1))


def _build_tx_rx(stim_cfg: dict):
    """Build the (tx_re, tx_im, rx_re, rx_im) int16 stimulus from stim_cfg.

    RX is TX delayed by ``target_delay`` (circular). Then, in order:
    - ``saturate_rx``: indices forced to the full-scale-negative code on both
      components - regression guard for mixer_dechirp's conj sign-extension.
    - ``force_tx`` / ``force_rx``: (idx, re, im) tuples that overwrite exact
      samples - used by the ``overflow`` config to drive TX*conj(RX) past
      +/-2**30 so the Q15 saturation is exercised.
    """
    tx_iq = _accumulate_samples(
        stim_cfg["ftw_start"],
        stim_cfg["ftw_slope"],
        stim_cfg["chirp_len"],
        bool(stim_cfg.get("triangle_en", False)),
        stim_cfg["stim_samples"],
    )
    tx_re = np.real(tx_iq).astype(np.int16)
    tx_im = np.imag(tx_iq).astype(np.int16)

    target_delay = stim_cfg.get("target_delay", 0)
    rx_re = np.roll(tx_re, target_delay)
    rx_im = np.roll(tx_im, target_delay)

    for idx in stim_cfg.get("saturate_rx", ()):
        rx_re[idx] = INT16_MIN
        rx_im[idx] = INT16_MIN

    for idx, re, im in stim_cfg.get("force_tx", ()):
        tx_re[idx], tx_im[idx] = re, im
    for idx, re, im in stim_cfg.get("force_rx", ()):
        rx_re[idx], rx_im[idx] = re, im

    return tx_re, tx_im, rx_re, rx_im


def _read_output(path: Path):
    """Parse output_data.txt -> (re, im) int64 arrays.

    A metavalue line ('X'/'U' bits) is a startup transient (the mixer pipeline
    before it fills) - map it to 0 rather than choking. The bit-exact checkers
    never see one; the dechirp spectral check tolerates a few leading zeros.
    """
    re_l, im_l = [], []
    with open(path) as f:
        for line in f:
            parts = line.split()
            re_l.append(0 if "X" in parts[0] or "U" in parts[0] else _from_bin(parts[0]))
            im_l.append(0 if "X" in parts[1] or "U" in parts[1] else _from_bin(parts[1]))
    return np.array(re_l, dtype=np.int64), np.array(im_l, dtype=np.int64)


def _from_bin(bits: str) -> int:
    val = int(bits, 2)
    width = len(bits)
    return val - (1 << width) if val & (1 << (width - 1)) else val


def _to_bin(val, width: int = DATA_WIDTH) -> str:
    return format(int(val) & ((1 << width) - 1), f"0{width}b")


def mixer_golden(
    tx_re: np.ndarray,
    tx_im: np.ndarray,
    rx_re: np.ndarray,
    rx_im: np.ndarray,
    delay: int,
    data_width: int = DATA_WIDTH,
) -> tuple[np.ndarray, np.ndarray]:
    """Bit-true golden output of mixer_dechirp.

    Returns (if_re, if_im) as int16 arrays, starting from the first valid
    output sample (after delay + DELAY_OVERHEAD pipeline fill).
    """
    offset = delay + DELAY_OVERHEAD
    n = min(len(tx_re), len(rx_re)) - offset
    if n <= 0:
        return np.array([], dtype=np.int16), np.array([], dtype=np.int16)

    a_re = tx_re[:n].astype(np.int64)
    a_im = tx_im[:n].astype(np.int64)
    b_re = rx_re[offset : offset + n].astype(np.int64)
    b_im = rx_im[offset : offset + n].astype(np.int64)

    # A * conj(B) = (a_re*b_re + a_im*b_im) + j*(a_im*b_re - a_re*b_im)
    pr = a_re * b_re + a_im * b_im
    pi = a_im * b_re - a_re * b_im

    # >> (W-1) is a truncating arithmetic shift; then saturate to int16 to match
    # q15_sat() in mixer_dechirp.vhd (the RTL clamps, it does not wrap).
    shift = data_width - 1
    lo, hi = -(1 << (data_width - 1)), (1 << (data_width - 1)) - 1
    if_re = np.clip(pr >> shift, lo, hi).astype(np.int16)
    if_im = np.clip(pi >> shift, lo, hi).astype(np.int16)
    return if_re, if_im


class mixer_checker:
    """VUnit pre_config/post_check for tb_mixer_dechirp."""

    def pre_config_wrapper(self, stim_cfg: dict, delay: int):
        def pre_config(output_path: str) -> bool:
            dump_lut(a_output_dir=output_path)

            tx_re, tx_im, rx_re, rx_im = _build_tx_rx(stim_cfg)

            stim_path = Path(output_path) / "stimulus.txt"
            with open(stim_path, "w") as f:
                for i in range(len(tx_re)):
                    f.write(
                        f"{_to_bin(tx_re[i])} {_to_bin(tx_im[i])} "
                        f"{_to_bin(rx_re[i])} {_to_bin(rx_im[i])}\n"
                    )
            return True

        return pre_config

    @staticmethod
    def _plot_if_spectrum(
        actual_iq: np.ndarray,
        ref_iq: np.ndarray,
        fs_hz: float,
        bw_hz: float,
        chirp_len: int,
        target_delay: int,
        delay: int,
        output_path: str,
    ) -> None:
        import matplotlib

        matplotlib.use("Agg")
        import matplotlib.pyplot as plt

        n = len(actual_iq)
        fft_len = min(chirp_len, n)
        win = np.hanning(fft_len)

        act_fft = np.fft.fft(actual_iq[:fft_len] * win)
        ref_fft = np.fft.fft(ref_iq[:fft_len] * win)

        act_db = 20 * np.log10(np.abs(act_fft) + 1e-30)
        ref_db = 20 * np.log10(np.abs(ref_fft) + 1e-30)
        act_db -= np.max(act_db)
        ref_db -= np.max(ref_db)

        bins = np.arange(fft_len)
        residual_samples = target_delay - delay - DELAY_OVERHEAD
        expected_bin = residual_samples * bw_hz / fs_hz

        fig, (ax1, ax2) = plt.subplots(2, 1, figsize=(10, 8))

        # spectrum
        ax1.plot(bins, ref_db, label="golden model", lw=2, alpha=0.5)
        ax1.plot(bins, act_db, label="captured (DUT)", lw=1, ls="--")
        ax1.axvline(
            expected_bin,
            color="r",
            ls=":",
            lw=1,
            label=f"expected bin {expected_bin:.1f} (residual {residual_samples} samples)",
        )
        ax1.set_xlabel("range bin")
        ax1.set_ylabel("dB (peak-relative)")
        ax1.set_title("IF spectrum (range FFT, one chirp period)")
        ax1.legend()
        ax1.grid(True, alpha=0.3)
        ax1.set_xlim(0, fft_len // 2)

        # time domain
        t_us = np.arange(min(n, 2 * fft_len)) / fs_hz * 1e6
        plot_n = len(t_us)
        ax2.plot(t_us, np.real(ref_iq[:plot_n]), label="golden Re", lw=2, alpha=0.5)
        ax2.plot(t_us, np.real(actual_iq[:plot_n]), label="captured Re", lw=1, ls="--")
        ax2.set_xlabel("time (us)")
        ax2.set_ylabel("amplitude (int16)")
        ax2.set_title("IF time domain")
        ax2.legend()
        ax2.grid(True, alpha=0.3)

        fig.tight_layout()
        fig.savefig(Path(output_path) / "if_spectrum.png", dpi=150)
        plt.close(fig)

    def post_check_wrapper(
        self,
        stim_cfg: dict,
        delay: int,
        capture_samples: int,
        fs_hz: float,
        bw_hz: float = 50e6,
    ):
        def post_check(output_path: str) -> bool:
            tx_re, tx_im, rx_re, rx_im = _build_tx_rx(stim_cfg)

            ref_re, ref_im = mixer_golden(tx_re, tx_im, rx_re, rx_im, delay)

            output_file = Path(output_path) / "output_data.txt"
            passed = True
            actual_re_list = []
            actual_im_list = []
            k = -1
            with open(output_file) as f:
                for k, line in enumerate(f):
                    parts = line.split()
                    act_re = _from_bin(parts[0])
                    act_im = _from_bin(parts[1])
                    actual_re_list.append(act_re)
                    actual_im_list.append(act_im)
                    if k >= len(ref_re):
                        print(
                            f"sample {k}: captured past reference length "
                            f"({len(ref_re)})"
                        )
                        passed = False
                        break
                    if act_re != ref_re[k] or act_im != ref_im[k]:
                        print(
                            f"sample {k}: actual=({act_re},{act_im}) "
                            f"ref=({ref_re[k]},{ref_im[k]})"
                        )
                        passed = False

            actual_count = k + 1
            if actual_count != capture_samples:
                print(
                    f"count mismatch: captured {actual_count}, "
                    f"expected {capture_samples}"
                )
                passed = False

            actual_iq = np.array(actual_re_list, dtype=np.float64) + 1j * np.array(
                actual_im_list, dtype=np.float64
            )
            ref_iq = ref_re[:actual_count].astype(np.float64) + 1j * ref_im[
                :actual_count
            ].astype(np.float64)

            self._plot_if_spectrum(
                actual_iq,
                ref_iq,
                fs_hz,
                bw_hz,
                stim_cfg["chirp_len"],
                stim_cfg.get("target_delay", 0),
                delay,
                output_path,
            )

            return passed

        return post_check

    def retune_post_check_wrapper(
        self, stim_cfg, delay, delay2, retune_at, capture_samples, fs_hz, bw_hz=50e6
    ):
        """i_ctrl_delay changed from ``delay`` to ``delay2`` mid-capture.

        The delay_line tap re-points ~immediately (r_delay is a 1-cycle load),
        no refill - the shift register is continuous. The RX stream position is
        also continuous across the retune, so post-retune the TX replica index
        just jumps back by delta = delay2 - delay while the RX index is
        unchanged: if[k] = tx[k - delta] * conj(rx[k + delay + 2]). That is
        mixer_golden(delay) on a TX array pre-rolled by delta. So the captured
        stream is g1 up to a boundary K (= RETUNE_AT + a fixed pulse-to-output
        latency), then g2; search a small window for K.
        """

        def post_check(output_path: str) -> bool:
            tx_re, tx_im, rx_re, rx_im = _build_tx_rx(stim_cfg)
            g1r, g1i = mixer_golden(tx_re, tx_im, rx_re, rx_im, delay)
            delta = delay2 - delay
            g2r, g2i = mixer_golden(
                np.roll(tx_re, delta), np.roll(tx_im, delta), rx_re, rx_im, delay
            )
            act_r, act_i = _read_output(Path(output_path) / "output_data.txt")

            n = len(act_r)
            if n != capture_samples:
                print(f"retune: count {n}, expected {capture_samples}")
                return False
            if n > min(len(g1r), len(g2r)):
                print(f"retune: golden too short ({min(len(g1r), len(g2r))} < {n})")
                return False

            for k in range(max(0, retune_at - 4), retune_at + 24):
                ref_r = np.concatenate([g1r[:k], g2r[k:n]])
                ref_i = np.concatenate([g1i[:k], g2i[k:n]])
                if np.array_equal(act_r, ref_r) and np.array_equal(act_i, ref_i):
                    return True

            ref_r = np.concatenate([g1r[:retune_at], g2r[retune_at:n]])
            bad = np.flatnonzero(act_r != ref_r)
            if bad.size:
                i = bad[0]
                print(f"retune: no boundary K in window; first diff at {i} "
                      f"(act={act_r[i]} ref@K={retune_at}={ref_r[i]})")
            return False

        return post_check

    def skip_post_check_wrapper(
        self, stim_cfg, delay, skip_at, skip_len, capture_samples, fs_hz, bw_hz=50e6
    ):
        """i_rx_data_valid held low for ``skip_len`` cycles mid-capture while TX
        valid and both data streams keep flowing.

        w_sample_valid follows RX, so the mixer just stops loading for the gap;
        the delay line keeps advancing on TX valid and the stimulus file stays
        TX/RX aligned, so the output is golden with one contiguous skip_len-wide
        hole and NO permanent slip afterwards. Search the hole position.
        """

        def post_check(output_path: str) -> bool:
            tx_re, tx_im, rx_re, rx_im = _build_tx_rx(stim_cfg)
            gr, gi = mixer_golden(tx_re, tx_im, rx_re, rx_im, delay)
            act_r, act_i = _read_output(Path(output_path) / "output_data.txt")

            n = len(act_r)
            if n != capture_samples:
                print(f"valid-skip: count {n}, expected {capture_samples}")
                return False
            if n + skip_len > len(gr):
                print(f"valid-skip: golden too short ({len(gr)} < {n + skip_len})")
                return False

            for hole in range(max(0, skip_at - 8), skip_at + 24):
                ref_r = np.delete(gr[: n + skip_len], np.s_[hole : hole + skip_len])
                ref_i = np.delete(gi[: n + skip_len], np.s_[hole : hole + skip_len])
                if np.array_equal(act_r, ref_r) and np.array_equal(act_i, ref_i):
                    return True

            ref_r = np.delete(gr[: n + skip_len], np.s_[skip_at : skip_at + skip_len])
            bad = np.flatnonzero(act_r != ref_r)
            if bad.size:
                i = bad[0]
                print(f"valid-skip: no hole position reproduces capture; first diff "
                      f"at {i} (act={act_r[i]} ref@hole={skip_at}={ref_r[i]})")
            return False

        return post_check


class dechirp_checker:
    """VUnit pre_config/post_check for tb_fmcw_core's "dechirp" integration test.

    End-to-end path: NCO -> internal delay_line (DECHIRP_DLY) -> mixer_dechirp
    -> IF_SEL mux -> o_adc_data. The tb feeds i_adc_data an ``echo_delay``-sample
    delayed copy of o_dac_data. This is a *plumbing / spectral* check - the
    bit-exact numerics are mixer_dechirp_tb's job. The IF must be a single clean
    tone at the beat bin for the residual (echo_delay - dechirp_dly - overhead);
    a few samples of pipeline slop shift the residual by <1 sample, absorbed by
    the +/-2.5 bin tolerance.
    """

    def pre_config_wrapper(self):
        def pre_config(output_path: str) -> bool:
            dump_lut(a_output_dir=output_path)  # DDS ROM for the fabric NCO
            dump_coeffs(a_output_dir=output_path)  # halfband decimator taps
            return True

        return pre_config

    def post_check_wrapper(
        self, chirp_len, echo_delay, dechirp_dly, capture_samples, fs_hz, bw_hz
    ):
        def post_check(output_path: str) -> bool:
            act_r, act_i = _read_output(Path(output_path) / "output_data.txt")
            n = len(act_r)
            ok = True
            if n != capture_samples:
                print(f"dechirp: captured {n}, expected {capture_samples}")
                ok = False

            m = chirp_len
            if n < 2 * m:
                print(f"dechirp: only {n} IF samples, need >= {2 * m}")
                return False

            # Average |FFT| over non-overlapping chirp-length windows: the beat
            # bin survives, the ramp-reset smear averages down.
            iq = act_r.astype(np.float64) + 1j * act_i.astype(np.float64)
            k = n // m
            mat = iq[: k * m].reshape(k, m) * np.hanning(m)
            spec = np.abs(np.fft.fft(mat, axis=1)).mean(axis=0)
            spec[0] = 0.0  # ignore DC (close-in leakage lands here)

            half = spec[: m // 2]
            peak = int(np.argmax(half))
            residual = echo_delay - dechirp_dly - DELAY_OVERHEAD
            expected = residual * bw_hz / fs_hz
            floor = np.median(half[half > 0]) + 1e-9
            prominence_db = 20.0 * np.log10(half[peak] / floor)
            print(
                f"dechirp: peak bin {peak}, expected ~{expected:.1f}, "
                f"prominence {prominence_db:.1f} dB"
            )

            self._plot(iq, half, peak, expected, fs_hz, output_path)

            if abs(peak - expected) > 2.5:
                print("dechirp: IF beat peak is off the expected bin")
                ok = False
            if prominence_db < 12.0:
                print("dechirp: IF beat peak is not prominent (mux/strobe wiring?)")
                ok = False
            return ok

        return post_check

    @staticmethod
    def _plot(iq, half, peak, expected, fs_hz, output_path):
        import matplotlib

        matplotlib.use("Agg")
        import matplotlib.pyplot as plt

        db = 20.0 * np.log10(half + 1e-30)
        db -= np.max(db)
        bins = np.arange(len(half))

        fig, (ax1, ax2) = plt.subplots(2, 1, figsize=(10, 8))
        ax1.plot(bins, db, lw=1)
        ax1.axvline(expected, color="r", ls=":", lw=1, label=f"expected bin {expected:.1f}")
        ax1.axvline(peak, color="g", ls="--", lw=1, label=f"peak bin {peak}")
        ax1.set_xlabel("range bin")
        ax1.set_ylabel("dB (peak-relative)")
        ax1.set_ylim(-100, 5)
        ax1.set_title("dechirp IF spectrum (|FFT| averaged over chirp-length windows)")
        ax1.legend()
        ax1.grid(True, alpha=0.3)

        n = min(len(iq), 512)
        t_us = np.arange(n) / fs_hz * 1e6
        ax2.plot(t_us, np.real(iq[:n]), lw=1, label="IF Re")
        ax2.plot(t_us, np.imag(iq[:n]), lw=1, label="IF Im", alpha=0.7)
        ax2.set_xlabel("time (us)")
        ax2.set_ylabel("amplitude (int16)")
        ax2.set_title("dechirp IF time domain (start of capture)")
        ax2.legend()
        ax2.grid(True, alpha=0.3)

        fig.tight_layout()
        fig.savefig(Path(output_path) / "if_spectrum.png", dpi=150)
        plt.close(fig)
