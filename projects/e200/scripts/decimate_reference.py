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

This restart alignment is a software convention, not yet cross-checked
against the actual RTL capture - that happens in step 4 (tb_fmcw_core,
"Chain bit-exact") once the fork exists. Flag it there if `decimate_golden`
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
    (the dds_lut.txt / dump_lut pattern, guide 5 job 1's "same files" applies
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
    run at import (the dds_lut.txt pattern) - a failure means someone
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

    x: input samples (int-valued; the delay line is never cleared, so it is
       implicitly zero-padded before x[0] - matching real hardware's
       power-on-zero, un-reset delay line - rather than waiting for the
       window to "fill" before producing anything).
    taps: this stage's U non-centre taps, in the symmetric order load_taps()
       returns (the file is a palindrome, so direction of application does
       not matter).
    restart_idx: sample indices in x tagging "first sample of a leg" -
       vetoes that sample's own output and forces the NEXT sample to
       produce (module docstring: why VETO, not just "arm").

    Returns (y, out_restart_idx): y is the int16 decimated output;
    out_restart_idx are the positions in y that carry the leg-start tag,
    to feed straight into the next stage's restart_idx (tag passthrough,
    guide 3.1).
    """
    u = len(taps)
    n_full = 2 * u - 1
    centre_delay = u - 1
    taps_arr = np.array(taps, dtype=np.int64)

    x = np.asarray(x, dtype=np.int64)
    n = len(x)
    xp = np.concatenate([np.zeros(n_full - 1, dtype=np.int64), x])
    restart_set = set(int(i) for i in restart_idx)

    y = []
    out_tags = []
    phase = False
    pending_tag = False
    for i in range(n):
        is_restart = i in restart_set
        produce = phase and not is_restart
        if produce:
            window = xp[i : i + n_full][::-1]  # index 0 = newest = x[i]
            upper = int(np.dot(taps_arr, window[0:n_full:2]))
            lower = int(window[centre_delay])
            acc = (upper >> 15) + (lower >> 1)  # two independent floors (2.3)
            y.append(int(np.clip(acc, INT16_MIN, INT16_MAX)))
            if pending_tag:
                out_tags.append(len(y) - 1)
                pending_tag = False
        if is_restart:
            phase = True
            pending_tag = True
        else:
            phase = not phase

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
    0..7."""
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
        x = np.arange(n * n_legs, dtype=np.int64)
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


if __name__ == "__main__":
    tests = [test_a, test_b, test_c, test_d, test_e]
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
