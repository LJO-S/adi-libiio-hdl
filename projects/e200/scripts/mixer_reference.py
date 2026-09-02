"""Bit-true golden model for mixer_dechirp.vhd - HDL test infrastructure only.

Matches the RTL: delay_line(TX, D) -> complex_mult(delayed_TX, conj(RX)) ->
Q15 truncation (bits [30:15] of the 33-bit product).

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

DELAY_OVERHEAD = 2
DATA_WIDTH = 16
INT16_MIN = -(1 << (DATA_WIDTH - 1))


def _build_tx_rx(stim_cfg: dict):
    """Build the (tx_re, tx_im, rx_re, rx_im) int16 stimulus from stim_cfg.

    RX is TX delayed by ``target_delay`` (circular). Any indices in
    ``saturate_rx`` are forced to the full-scale-negative code on both
    components - the regression guard for mixer_dechirp's conj sign-extension
    (mixer_golden handles INT16_MIN correctly, it never negates b_im).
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

    return tx_re, tx_im, rx_re, rx_im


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

    shift = data_width - 1
    if_re = (pr >> shift).astype(np.int16)
    if_im = (pi >> shift).astype(np.int16)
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
