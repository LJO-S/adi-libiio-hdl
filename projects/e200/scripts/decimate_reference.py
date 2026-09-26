"""Bit-true golden model for the I5 halfband decimator cascade - HDL test
infrastructure only.

All references to "guide" below are to the root's /doc/**/Phase5 guide.

Three cascaded decimate-by-2 halfband stages (guide 2.1/2.2). Each stage
stores only its U non-centre nonzero taps (the centre tap is an implicit 0.5,
and the remaining even-offset taps are structurally zero and never stored) -
see guide 2.3. This module never designs its own taps (guide 5, job 1): it
reads the same HBF_16_*.txt files init_ram_from_file reads, generated once
upstream (guide 4.1, unity_dc_gain=True) and checked in.

Restart semantics (guide 2.4/3.1), derived here rather than assumed: a
restart-tagged input sample VETOES that sample's own output (regardless of
whatever the running decimation phase says) and forces the *following*
sample to produce - this is the only convention under which
`hb_stage_golden`/`decimate_golden` give exactly `floor(leg_len / 2)` outputs
per leg unconditionally, matching guide 2.4's "N // 8 outputs for ANY N". A
"phase carries the boundary" convention (restart only arms the next sample,
without vetoing the current one) was tried first and produces an off-by-one
extra output on ODD-length legs specifically - ruled out because it breaks
the invariant only when N is odd, one of the required test cases.

This restart *count/tagging* logic (which samples produce, which output
carries the leg-start tag) has held up under an independent, architecture-
level cross-check (2026-09-20, see hb_stage_golden's own docstring): a
register-accurate reimplementation agrees on every output count and every
tag position. What did NOT hold up was `hb_stage_golden`'s original sample
computation, which modeled a fixed window into raw sample position rather
than the RTL's actual transposed-FIR/classification-stream structure - fixed
in the same pass. That cross-check was still Python-vs-Python (an
independent model of the RTL's logic, not the RTL itself); the real
hardware/RTL-simulation cross-check is still step 4 (tb_fmcw_core, "Chain
bit-exact") once the fork exists. Flag it there if `decimate_golden`
disagrees with a real capture.
"""

from pathlib import Path

import numpy as np

SCRIPT_DIR = Path(__file__).parent
DECIMATE_DIR = (SCRIPT_DIR / ".." / "src" / "decimate").resolve()

DATA_WIDTH = 16
INT16_MIN = -(1 << (DATA_WIDTH - 1))
INT16_MAX = (1 << (DATA_WIDTH - 1)) - 1

TAP_FILES = ("HBF_16_0.txt", "HBF_16_1.txt", "HBF_16_2.txt")
# halfband_decimate_pkg.vhd's C_NUM_TAPS_UPPER / C_NUM_TAPS_LOWER at atten_db=55
# (guide 4.1). NUM_TAPS_LOWER = U/2 - 1 is the RTL's own register count for
# the centre-path delay - it runs at the DECIMATED rate internally, so it is
# roughly half the raw-sample delay. hb_stage_golden below doesn't use it: it
# needs the conceptual raw-sample delay (U - 1), not this rate-specific
# implementation count - kept here only as a documented cross-reference to
# the package.
NUM_TAPS_UPPER = (4, 6, 14)
NUM_TAPS_LOWER = (1, 2, 6)

PASSBAND_W = 2 * np.pi * 0.4 / 8  # 0.4 * FS_IF, FS_IF = fs/8, in fs-normalised radians
DECIM_RATIO = 8


def _from_bin(bits: str) -> int:
    val = int(bits, 2)
    width = len(bits)
    return val - (1 << width) if val & (1 << (width - 1)) else val


def load_taps(a_dir: Path = DECIMATE_DIR) -> list[list[int]]:
    """
    Read the three checked-in coefficient files as signed Q15 ints.
    """
    taps = []
    for name in TAP_FILES:
        lines = [
            line.strip()
            for line in (Path(a_dir) / name).read_text().splitlines()
            if line.strip()
        ]
        taps.append([_from_bin(b) for b in lines])
    return taps


def dump_coeffs(a_output_dir: str, a_src_dir: Path = DECIMATE_DIR) -> None:
    """Copy the three checked-in, static HBF_16_*.txt files into a_output_dir
    (the dds_init.txt / dump_lut pattern, guide 5 job 1's "same files" applies
    here too - copy, don't regenerate). Needed because every VUnit test runs
    in its own isolated sim directory, so a plain relative G_INIT_FILE only
    resolves for whichever config a pre_config hook has actually populated.
    """
    import shutil

    out = Path(a_output_dir)
    out.mkdir(parents=True, exist_ok=True)
    for name in TAP_FILES:
        shutil.copyfile(Path(a_src_dir) / name, out / name)


def _stage_impulse_response(a_taps: list[int]) -> np.ndarray:
    """Full N = 2U-1 tap impulse response (float, Q15/32768 + implicit centre
    0.5) - for the frequency-response check only. hb_stage_golden below never
    builds this: it keeps the upper/lower accumulation paths separate and
    integer.
    """
    u = len(a_taps)
    n = 2 * u - 1
    h = np.zeros(n)
    h[u - 1] = 0.5
    h[0:n:2] = np.array(a_taps, dtype=np.float64) / 32768.0
    return h


def cascade_response(
    a_taps: list[list[int]], a_n_freqs: int = 4096
) -> tuple[float, float]:
    """(droop_db at 0.4*FS_IF, worst_alias_db) for the 3-stage cascade,
    referenced to the stage-1 (undecimated) input rate.

    H_total(w) = H1(w) * H2(2w) * H3(4w)
    Each stage's transfer function evaluated at the frequency it actually sees,
    since stage k runs at fs / 2**(k-1) (the noble identity for a decimator cascade).
    """
    hs = [_stage_impulse_response(t) for t in a_taps]

    def H(h, w):
        n = np.arange(len(h))
        return np.sum(h[None, :] * np.exp(-1j * np.outer(w, n)), axis=1)

    def h_total(w):
        return H(hs[0], w) * H(hs[1], 2 * w) * H(hs[2], 4 * w)

    droop_db = 20 * np.log10(np.abs(h_total(np.array([PASSBAND_W])))[0])

    worst = 0.0
    for k in range(1, DECIM_RATIO // 2 + 1):
        centre = k * 2 * np.pi / DECIM_RATIO
        lo, hi = max(0.0, centre - PASSBAND_W), min(np.pi, centre + PASSBAND_W)
        if hi <= lo:
            continue
        w = np.linspace(lo, hi, a_n_freqs)
        worst = max(worst, np.max(np.abs(h_total(w))))
    alias_db = 20 * np.log10(worst + 1e-30)

    return droop_db, alias_db


def check_taps(a_taps: list[list[int]] = None) -> None:
    """Assert the checked-in coefficients are what 2.3/4.1 require. Meant to
    run at import (the dds_init.txt pattern) - a failure means someone
    regenerated the coefficients with unity_dc_gain off (guide 4.1/5): fix
    the generator invocation, do not patch the taps (2.3 derives why patching
    is fundamentally worse, not just uglier).
    """
    if a_taps is None:
        a_taps = load_taps()
    assert len(a_taps) == 3, f"expected 3 stages, got {len(a_taps)}"
    for i, (t, u) in enumerate(zip(a_taps, NUM_TAPS_UPPER)):
        assert len(t) == u, f"stage {i}: expected {u} taps, got {len(t)}"
        assert t == t[::-1], f"stage {i}: non-centre taps not symmetric"
        assert sum(t) == 16384, f"stage {i}: taps sum to {sum(t)}, not 16384"

    droop_db, alias_db = cascade_response(a_taps)
    assert droop_db > -0.1, f"cascade droop {droop_db:.3f} dB exceeds -0.1 dB"
    assert alias_db < -50.0, f"cascade worst alias {alias_db:.2f} dB exceeds -50 dB"


def hb_stage_golden(
    x: np.ndarray, taps: list[int], restart_idx
) -> tuple[np.ndarray, list[int]]:
    """One halfband decimate-by-2 stage (guide 2.3/2.4).

    This mirrors the RTL's actual architecture (halfband_decimate_stage.vhd),
    not a window into raw sample position - the two are NOT equivalent, and
    an earlier fixed-window version of this function was wrong. The RTL is a
    TRANSPOSED FIR: r_delay_line_upper only advances on actual upper-
    classified samples (r_valid='1'), and r_delay_line_lower is G_NUM_TAPS_
    LOWER+1 = u//2 entries deep, shifting the SAME way. A restart forces the
    triggering sample to be classified "lower" (r_data_lower <= i_data)
    regardless of what continued alternation would have given it - after an
    ODD-length leg this creates two consecutive "lower" classifications (a
    genuine discontinuity), which a fixed-parity/fixed-offset window model
    cannot see, because on an ODD leg the window's assumed upper/lower
    parity silently drifts out of sync with which raw samples the RTL
    actually routed to r_data_upper vs r_data_lower. After an EVEN-length
    leg the restart's forced classification coincides with what continued
    alternation would already give, so there is no discontinuity and a
    window model happens to still agree there - which is exactly why this
    was easy to miss: every stage in the required test_c leg lengths
    (5656/5660/5661/5663/262) is even EXCEPT stage 3's own (odd) input leg
    length, and test_c's WARMUP margin swallowed the resulting transient
    without anyone noticing it was hiding a real divergence, not just normal
    settling. Found by an independent register-accurate reimplementation
    (2026-09-20) that cross-checked bit-for-bit against this function and
    disagreed for ~13/707 outputs per leg at the real SWEEP_LEN=5660 (stage
    3 sees leg 1415, odd) - first divergence exactly at the second leg's
    first output, confirming a transient-after-restart mechanism rather than
    a general disagreement (tag/count logic was never wrong - see
    test_transient_regression below for the reproduction).

    x: input samples (int-valued; delay lines are never cleared, matching
       real hardware's power-on-zero, un-reset registers).
    taps: this stage's U non-centre taps, in the symmetric order load_taps()
       returns (the file is a palindrome, so direction of application does
       not matter for the dot product itself, though it must stay consistent
       with how upper_hist is built below).
    restart_idx: sample indices in x tagging "first sample of a leg" -
       vetoes that sample's own output and forces the NEXT sample to
       produce (module docstring: why VETO, not just "arm"). The restart
       sample's OWN value still gets stored as this stage's "lower" sample
       (r_data_lower <= i_data in the RTL) - it is not discarded, only its
       own output is.

    Returns (y, out_restart_idx): y is the int16 decimated output;
    out_restart_idx are the positions in y that carry the leg-start tag,
    to feed straight into the next stage's restart_idx (tag passthrough,
    guide 3.1).
    """
    u = len(taps)
    taps_arr = np.array(taps, dtype=np.int64)
    restart_set = set(int(i) for i in restart_idx)

    upper_hist = [0] * u  # last u samples actually routed to upper, newest first
    lower_hist = [0] * (u // 2)  # r_delay_line_lower's own depth, newest first
    sel = False  # r_sel: True means the NEXT accepted sample is "upper"
    data_lower = 0  # r_data_lower

    y = []
    out_tags = []
    pending_tag = False
    for i in range(len(x)):
        xi = int(x[i])
        if i in restart_set:
            sel, data_lower, pending_tag = True, xi, True
            continue
        if sel:
            upper_hist = [xi] + upper_hist[:-1]
            lower_hist = [data_lower] + lower_hist[:-1]
            upper = int(np.dot(taps_arr, np.array(upper_hist, dtype=np.int64)))
            lower = lower_hist[-1]
            acc = (upper >> 15) + (lower >> 1)  # two independent floors (2.3)
            y.append(int(np.clip(acc, INT16_MIN, INT16_MAX)))
            if pending_tag:
                out_tags.append(len(y) - 1)
                pending_tag = False
            sel = False
        else:
            data_lower, sel = xi, True

    return np.array(y, dtype=np.int16), out_tags


def decimate_golden(
    x: np.ndarray, all_taps: list[list[int]], restart_idx
) -> tuple[np.ndarray, list[int]]:
    """The three stages in sequence (guide 2.4): each stage's restart is the
    previous stage's tagged output indices - the tag lane's software
    equivalent (guide 3.1).
    """
    idx = restart_idx
    for taps in all_taps:
        x, idx = hb_stage_golden(x, taps, idx)
    return x, idx


def _read_output(path: Path):
    """Parse tb_fmcw_core's dechirp-mode output_data.txt -> (re, im, sync)
    int64 arrays. Rows are "o_adc_data_0 o_adc_data_1 o_dma_sync"; the sync
    column is what lets a checker find a period boundary in the file instead
    of assuming the capture was armed on one.

    Local copy of mixer_reference's _read_output - not imported from there,
    since mixer_reference already imports dump_coeffs from this module and a
    reverse import would be circular.
    """
    re_l, im_l, sync_l = [], [], []
    with open(path) as f:
        for line in f:
            parts = line.split()
            re_l.append(
                0 if "X" in parts[0] or "U" in parts[0] else _from_bin(parts[0])
            )
            im_l.append(
                0 if "X" in parts[1] or "U" in parts[1] else _from_bin(parts[1])
            )
            sync_l.append(1 if len(parts) > 2 and parts[2] == "1" else 0)
    return (
        np.array(re_l, dtype=np.int64),
        np.array(im_l, dtype=np.int64),
        np.array(sync_l, dtype=np.int64),
    )


def _first_sync_rise(sync: np.ndarray) -> int:
    """Index of the first 0 -> 1 edge in the captured o_dma_sync column, i.e.
    the start of the first whole sync window in the section. -1 if there is
    none. The tb arms mid-period so row 0 is always unmarked.
    """
    for i in range(1, len(sync)):
        if sync[i] == 1 and sync[i - 1] == 0:
            return i
    return -1


class decimate_chain_checker:
    """VUnit post_check for tb_fmcw_core's "decimate-chain" integration test
    (guide 3.4 "Chain bit-exact").

    DECIMATE_SEL is live (not commit-latched) and the NCO+mixer IF is exactly
    periodic, so the test captures the SAME stream twice - passthrough
    (decim_sel=0) then decimated (decim_sel=1) - instead of this checker
    modelling NCO+mixer too: mixer_dechirp_tb already owns the mixer's own
    bit-exact numerics, so the only thing unproven here is the decimator in
    situ, checked by feeding decimate_golden the passthrough capture as its
    input and comparing against the decimated capture.

    Each section holds k+1 periods captured from an arbitrary point
    mid-period; the period boundary inside it is located from the o_dma_sync
    column (minus the per-mode lag above) and the k whole periods after it
    are what gets compared.

    The DUT's delay lines hold the previous period's history (never cleared,
    guide 2.4); decimate_golden starts from zero. Priming with one tiled
    period of the (periodic) passthrough capture and dropping the
    corresponding leading model outputs removes that startup mismatch - see
    the "primed" comment below.
    """

    def post_check_wrapper(self, chirp_len: int, triangle_en: bool, k: int):
        def post_check(output_path: str) -> bool:
            act_r, act_i, act_sync = _read_output(Path(output_path) / "output_data.txt")

            period_len = chirp_len * (2 if triangle_en else 1)
            # Decimated count is per-leg (chirp_len // 8) THEN doubled for
            # triangle - not period_len // 8, which floor-divides wrong
            # whenever chirp_len isn't a multiple of 8 (matches
            # tb_fmcw_core's v_dec_period computation exactly).
            dec_period = (chirp_len // DECIM_RATIO) * (2 if triangle_en else 1)
            n_pass = (k + 1) * period_len
            n_dec = (k + 1) * dec_period

            if len(act_r) != n_pass + n_dec:
                print(
                    f"decimate-chain: captured {len(act_r)}, expected "
                    f"{n_pass + n_dec} ({n_pass} passthrough + {n_dec} decimated)"
                )
                return False

            # Sync opens on the period-tagged sample (lag 0), so the first edge is the boundary.
            b_pass = _first_sync_rise(act_sync[:n_pass])
            b_dec = _first_sync_rise(act_sync[n_pass:])
            if b_pass < 0 or b_dec < 0:
                print(
                    "decimate-chain: no whole o_dma_sync window in a section "
                    f"(passthrough boundary {b_pass}, decimated {b_dec})"
                )
                return False
            if b_pass + k * period_len > n_pass or b_dec + k * dec_period > n_dec:
                print(
                    f"decimate-chain: boundary too late to fit {k} periods "
                    f"(passthrough {b_pass}/{period_len}, "
                    f"decimated {b_dec}/{dec_period})"
                )
                return False

            taps = load_taps()
            ok = True
            for name, chan in (("I", act_r), ("Q", act_i)):
                raw = chan[b_pass : b_pass + k * period_len]
                dec = chan[n_pass + b_dec : n_pass + b_dec + k * dec_period]
                # raw is exactly period_len-periodic in steady state and now
                # starts at a period (== leg) boundary, so tiling its own
                # first period on as a stand-in for "whatever came before"
                # is exact, not an approximation - decimate_golden's delay
                # lines see the same history the DUT's would have.
                primed = np.concatenate([raw[:period_len], raw])
                restart_idx = list(range(0, len(primed), chirp_len))
                ref, _ = decimate_golden(primed, taps, restart_idx)
                ref = ref[dec_period:]

                if not np.array_equal(ref, dec):
                    n_bad = int(np.sum(ref != dec)) if len(ref) == len(dec) else -1
                    print(
                        f"decimate-chain[{name}]: mismatch vs decimate_golden "
                        f"({n_bad if n_bad >= 0 else 'length differs, ' + str(len(ref)) + ' vs ' + str(len(dec))})"
                    )
                    ok = False
            return ok

        return post_check


class halfband_decimate_checker:
    """VUnit pre_config/post_check for the standalone tb_halfband_decimate
    (G3.4 "per stage and as the cascade"). The tb drives valid on EVERY clock,
    the tightest spacing the stage pipeline sees - tb_fmcw_core only ever
    drives 1 valid in 16.

    input_data.txt rows are "<data> <tag>", output_data.txt rows are
    "<o_data> <o_tag>". Tag bit0 is the restart; the whole 2-bit value rides
    the tag lane, so a restart tagged 3 must come out tagged 3.

    The tb stops the moment the input file ends, so the last outputs are
    still in the pipeline. The stimulus therefore gets FLUSH zeros appended,
    decimate_golden sees the same padded input, and the check is: the capture
    is an exact prefix of the model (data AND tag), long enough to cover every
    output that depends on a real (non-flush) sample.
    """

    FLUSH = 256
    MIN_LEG = 8  # shortest leg that still yields one output per restart at stage 3

    def __init__(self, a_seed: int = 42):
        self.rng = np.random.default_rng(a_seed)

    def stimulus(self, a_kind: str, a_n: int) -> tuple[np.ndarray, np.ndarray]:
        """(data, tag) per input sample."""
        tag = np.zeros(a_n, dtype=np.int64)
        if a_kind == "random":
            x = self.rng.integers(INT16_MIN, INT16_MAX + 1, size=a_n, dtype=np.int64)
        elif a_kind == "square":
            # Full-scale square: the Gibbs overshoot drives every stage into its clip.
            x = np.where((np.arange(a_n) // 64) % 2 == 0, INT16_MAX, INT16_MIN).astype(np.int64)
        elif a_kind == "dc":
            x = np.concatenate(
                [np.full(a_n // 2, INT16_MAX), np.full(a_n - a_n // 2, INT16_MIN)]
            ).astype(np.int64)
        elif a_kind in ("restart-random", "restart-short"):
            x = self.rng.integers(INT16_MIN, INT16_MAX + 1, size=a_n, dtype=np.int64)
            if a_kind == "restart-random":
                # Arbitrary legs, every mod-8 residue likely, plus a few long ones.
                legs = self.rng.integers(self.MIN_LEG, 300, size=a_n)
            else:
                # Shortest legs, cycling through all 8 residues mod 8.
                legs = np.resize(np.arange(self.MIN_LEG, self.MIN_LEG + 8), a_n)
            starts = np.cumsum(np.concatenate([[0], legs]))
            starts = starts[starts < a_n]
            # Mix leg-only (1) and period+leg (3) tags so the full 2-bit value is checked.
            tag[starts] = self.rng.choice([1, 3], size=len(starts))
        else:
            raise ValueError(f"unknown stimulus {a_kind}")
        return x, tag

    def _padded(self, a_stim):
        x, tag = a_stim
        pad = np.zeros(self.FLUSH, dtype=np.int64)
        return np.concatenate([x, pad]), np.concatenate([tag, pad])

    def pre_config_wrapper(self, a_stim):
        x, tag = self._padded(a_stim)

        def pre_config(output_path: str) -> bool:
            dump_coeffs(output_path)
            with open(Path(output_path) / "input_data.txt", "w") as f:
                for v, t in zip(x, tag):
                    f.write(f"{int(v) & 0xFFFF:016b} {int(t):02b}\n")
            return True

        return pre_config

    def post_check_wrapper(self, a_stim):
        x, tag = self._padded(a_stim)
        # Outputs from real samples only; restarts veto samples, so this is < len // 8.
        n_real = len(
            decimate_golden(a_stim[0], load_taps(), list(np.flatnonzero(a_stim[1] & 1)))[0]
        )

        def post_check(output_path: str) -> bool:
            act, act_tag = [], []
            with open(Path(output_path) / "output_data.txt") as f:
                for line in f:
                    parts = line.split()
                    if parts:
                        act.append(_from_bin(parts[0]))
                        act_tag.append(int(parts[1], 2))
            act, act_tag = np.array(act, dtype=np.int64), np.array(act_tag, dtype=np.int64)

            restarts = np.flatnonzero(tag & 1)
            ref, ref_tag_idx = decimate_golden(x, load_taps(), list(restarts))
            ref = ref.astype(np.int64)
            if len(ref_tag_idx) != len(restarts):
                print(
                    f"halfband_decimate: stimulus bug, {len(restarts)} restarts but "
                    f"{len(ref_tag_idx)} tagged model outputs (leg shorter than {self.MIN_LEG}?)"
                )
                return False
            ref_tag = np.zeros(len(ref), dtype=np.int64)
            ref_tag[ref_tag_idx] = tag[restarts]

            if len(act) < n_real:
                print(f"halfband_decimate: {len(act)} outputs, need >= {n_real}")
                return False
            if len(act) > len(ref):
                print(f"halfband_decimate: {len(act)} outputs, model only has {len(ref)}")
                return False
            ok = True
            for name, a, r in (("data", act, ref), ("tag", act_tag, ref_tag)):
                bad = np.flatnonzero(a != r[: len(a)])
                if len(bad):
                    i = int(bad[0])
                    print(
                        f"halfband_decimate: {name} {len(bad)}/{len(a)} mismatches, "
                        f"first at {i}: rtl {a[i]} vs model {r[i]}"
                    )
                    ok = False
            if ok:
                print(
                    f"halfband_decimate: {len(act)} outputs bit-exact, "
                    f"{int(np.count_nonzero(act_tag))} tags"
                )
            return ok

        return post_check


# ---------------------------------------------------------------------------
# Offline tests (guide 5), plain asserts, no board.


def test_a():
    """(a) chain frequency response: droop at 0.4*FS_IF better than -0.1 dB,
    worst alias below -50 dB (design target: -0.03 dB / -51.4 dB)."""
    taps = load_taps()
    droop_db, alias_db = cascade_response(taps)
    print(f"test_a: droop {droop_db:.3f} dB, worst alias {alias_db:.2f} dB")
    ok = droop_db > -0.1 and alias_db < -50.0
    if not ok:
        print("test_a: FAIL threshold(s) above")
    return ok


def test_b():
    """(b) DC in gives DC out to within one count, and equal to the exact
    expected floor-bias values (+32767 -> 32766, -32768 -> -32768)."""
    taps = load_taps()
    ok = True
    for dc, expected in ((32767, 32766), (-32768, -32768)):
        x = np.full(400, dc, dtype=np.int64)
        y, _ = decimate_golden(x, taps, [0])
        last = int(y[-1])
        if abs(last - dc) > 1:
            print(f"test_b: DC {dc} -> {last}, off by more than one count")
            ok = False
        if last != expected:
            print(f"test_b: DC {dc} -> {last}, expected exactly {expected}")
            ok = False
    return ok


def test_c():
    """(c) a ramp of step 1 with restarts at its drops gives N // 8 outputs
    per leg and a ramp of step exactly 8 inside each leg, for N mod 8 =
    0..7. The ramp wraps each leg, like r_ramp_counter on the board."""
    taps = load_taps()
    # Samples after ANY leg boundary that still mix old/new-leg data through
    # the cascade's combined delay-line "memory" (guide 2.4: delay lines are
    # never cleared, at any stage, at any boundary - not just the very first
    # one - so this recurs at every tag, not only tags[0]). The restart
    # mechanism only guarantees the COUNT (floor(leg_len/2) per leg,
    # unconditionally - checked separately below); "ramp of step exactly 8"
    # is the steady-state claim once each boundary has passed.
    WARMUP = 16
    ok = True
    for n in (5656, 5660, 5661, 5663, 262):
        n_legs = 4
        x = np.concatenate([np.arange(n, dtype=np.int64)] * n_legs)
        restart_idx = list(range(0, n * n_legs, n))
        y, tags = decimate_golden(x, taps, restart_idx)

        expected_per_leg = n // 8
        bounds = tags + [len(y)]
        counts = [bounds[i + 1] - bounds[i] for i in range(len(tags))]
        if counts != [expected_per_leg] * len(counts):
            print(
                f"test_c: n={n}: per-leg counts {counts}, expected all {expected_per_leg}"
            )
            ok = False

        steps = np.diff(y.astype(np.int64))

        # Fail if the transient reaches the end of WARMUP, so it bounds rather than hides it.
        for _i, _m in enumerate(tags):
            _leg_end = bounds[_i + 1]
            _last_bad = -1
            for _j in range(_m, min(_leg_end, len(steps))):
                if steps[_j] != 8:
                    _last_bad = _j - _m
            if _last_bad >= WARMUP:
                print(
                    f"test_c: n={n}: transient after tag {_m} runs "
                    f"{_last_bad + 1} outputs, WARMUP={WARMUP} no longer "
                    f"bounds it"
                )
                ok = False

        excluded = set()
        for m in tags:
            excluded.update(range(max(0, m - 1), m + WARMUP))
        for i, step in enumerate(steps):
            if i in excluded:
                continue
            if step != 8:
                print(f"test_c: n={n}: step at output {i} is {step}, not 8")
                ok = False
                break
    return ok


def test_transient_regression():
    """Regression test for the transient-after-restart bug found 2026-09-20
    (hb_stage_golden's docstring). test_c's WARMUP margin deliberately
    excludes this exact region, so it cannot catch a regression here - this
    test checks an EXACT value inside the transient instead, hand-derived
    from the RTL's classification rules (module docstring), independent of
    hb_stage_golden's own code:

    Stage 0 taps (U=4): [-1089, 9281, 9281, -1089]. x[n] = n+1 (n=0..13,
    values 1..14, all distinct/nonzero so no step of the derivation can
    silently pass on a 0). Two legs of length 7, restarts at [0, 7] (leg
    length 7 is odd, so this exercises exactly the "two consecutive lower
    classifications" discontinuity).

    Classification sequence by hand, tracing p_register_input's rules:
      i=0: restart -> lower, vetoed (x=1 -> data_lower)
      i=1: upper, PRODUCES (y[0]).  upper_hist=[2,0,0,0]  lower_hist=[1,0]
      i=2: lower (x=3 -> data_lower)
      i=3: upper, PRODUCES (y[1]).  upper_hist=[4,2,0,0]  lower_hist=[3,1]
      i=4: lower (x=5 -> data_lower)
      i=5: upper, PRODUCES (y[2]).  upper_hist=[6,4,2,0]  lower_hist=[5,3]
      i=6: lower (x=7 -> data_lower) - never produces, about to be clobbered
      i=7: restart -> lower, vetoed (x=8 -> data_lower, OVERWRITES x=7's 6
           entirely; x=7 is never used anywhere - this is the real hardware
           consequence of two lower classifications landing back to back,
           not a modelling artefact)
      i=8: upper, PRODUCES (y[3], leg 2's first output).
           upper_hist = [9, 6, 4, 2]   (x=1 from leg 1 still in there - "the
                                        first outputs of a leg are computed
                                        partly from the previous leg's
                                        samples", guide 2.4)
           lower_hist = [8, 5]

    y[3] = clip16((dot([-1089,9281,9281,-1089], [9,6,4,2]) >> 15)
                   + (5 >> 1))
         = clip16((80831 >> 15) + (5 >> 1)) = clip16(2 + 2) = 4

    A fixed-window model (the original, wrong implementation) computes this
    from a contiguous slice of raw sample position instead of the actual
    classification stream, and gets a different (wrong) answer here.
    """
    taps0 = load_taps()[0]
    x = np.arange(1, 15, dtype=np.int64)
    y, tags = hb_stage_golden(x, taps0, [0, 7])

    ok = True
    if tags != [0, 3]:
        print(f"test_transient_regression: tags={tags}, expected [0, 3]")
        ok = False
    if len(y) < 4 or int(y[3]) != 4:
        print(
            f"test_transient_regression: y[3]={y[3] if len(y) > 3 else 'MISSING'}, expected 4"
        )
        ok = False
    return ok


def test_d():
    """(d) the checked-in init files parse and pass check_taps()."""
    try:
        check_taps()
        return True
    except AssertionError as e:
        print(f"test_d: {e}")
        return False


def test_e():
    """(e) saturation: a sign-matched full-scale burst clips at
    +32767/-32768 and does not wrap. Stage 3 (27 taps, sum|h|=1.54 per guide
    2.3) is the one whose gain can actually exceed unity.

    Only odd sample indices ever produce an output after a restart at index
    0 (module docstring: restart vetoes index 0 itself). The K=27-long
    matched burst must therefore land on x[1:K+1], not x[0:K] - the window
    that actually fires is the one ending on the smallest odd index >= K-1,
    which is K (28 total samples, x[0] unused)."""
    taps = load_taps()[2]
    h = _stage_impulse_response(taps)
    k = len(h)
    sign = np.sign(h[::-1])
    sign[sign == 0] = 1.0

    ok = True
    for polarity, expected_rail in ((1, INT16_MAX), (-1, INT16_MIN)):
        x = np.zeros(k + 1, dtype=np.int64)
        x[1 : k + 1] = (polarity * 32767 * sign).astype(np.int64)
        y, _ = hb_stage_golden(x, taps, [0])
        if expected_rail not in y:
            print(
                f"test_e: polarity {polarity}: rail {expected_rail} never reached, "
                f"max |y|={np.max(np.abs(y))}"
            )
            ok = False
        if np.any(y > INT16_MAX) or np.any(y < INT16_MIN):
            print(f"test_e: polarity {polarity}: output outside int16 range - wrapped?")
            ok = False
    return ok


def test_f():
    """Regression test for decimate_chain_checker's priming/dropping trick
    (guide 3.4 "Chain bit-exact", tb_fmcw_core's "decimate-chain" test).

    The checker only ever sees K periods captured from some arbitrary period
    offset into a hardware run - never the true history the DUT's delay
    lines actually hold. It reconstructs an equivalent history by tiling the
    (periodic) capture's own first period on the front and dropping the
    corresponding leading model outputs. This checks that reconstruction is
    EXACT against a real zero-initialized decimate_golden run that has seen
    every period from t=0, across sawtooth and triangle, several capture
    start offsets, and the real SWEEP_LEN=5660.
    """
    taps = load_taps()

    def run_case(chirp_len, triangle, num_periods, capture_start_period, k, seed):
        rng = np.random.default_rng(seed)
        period_len = chirp_len * (2 if triangle else 1)
        dec_period = (chirp_len // DECIM_RATIO) * (2 if triangle else 1)

        # One random period, tiled - "exactly periodic in steady state".
        one_period = rng.integers(-30000, 30000, size=period_len, dtype=np.int64)
        full = np.tile(one_period, num_periods)
        full_restart_idx = list(range(0, len(full), chirp_len))
        ref_full, _ = decimate_golden(full, taps, full_restart_idx)

        # What a hardware capture gives: K periods starting mid-stream, with
        # real (non-zero) prior history the checker never gets to see.
        s = capture_start_period * period_len
        raw = full[s : s + k * period_len]
        dec_true = ref_full[
            capture_start_period * dec_period : (capture_start_period + k) * dec_period
        ]

        # The checker's own reconstruction, from `raw` alone.
        primed = np.concatenate([raw[:period_len], raw])
        restart_idx = list(range(0, len(primed), chirp_len))
        ref, _ = decimate_golden(primed, taps, restart_idx)
        ref = ref[dec_period:]

        return np.array_equal(ref, dec_true)

    cases = [
        (262, False, 10, 3, 4, 1),
        (262, True, 10, 3, 4, 2),
        (262, True, 8, 1, 4, 3),
        (256, False, 10, 5, 4, 4),
        (5660, True, 6, 2, 3, 5),
    ]
    ok = True
    for chirp_len, triangle, num_periods, start, k, seed in cases:
        if not run_case(chirp_len, triangle, num_periods, start, k, seed):
            print(
                f"test_f: chirp_len={chirp_len} triangle={triangle} "
                f"start_period={start} k={k}: priming reconstruction mismatch"
            )
            ok = False
    return ok


if __name__ == "__main__":
    tests = [test_a, test_b, test_c, test_transient_regression, test_d, test_e, test_f]
    failures = 0
    for t in tests:
        try:
            if t():
                print(f"PASS  {t.__name__}")
            else:
                print(f"FAIL  {t.__name__}")
                failures += 1
        except Exception as e:
            print(f"FAIL  {t.__name__}: {type(e).__name__}: {e}")
            failures += 1

    print(f"\n{len(tests) - failures}/{len(tests)} passed")
    if failures:
        raise SystemExit(1)
