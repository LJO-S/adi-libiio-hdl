"""Constrained equiripple halfband design: minimise peak stopband at unity DC gain.

WHY THIS EXISTS
===============
A halfband used as a decimator is often implemented with its centre tap applied
as a hardcoded arithmetic shift (`>> 1`, i.e. exactly 0.5) while every other tap
goes through the multiply-accumulate path. Every non-centre tap then sits at an
ODD offset from the centre, and since `cos(k*(pi - w)) = -cos(k*w)` for odd k,
those terms flip sign under `w -> pi - w` while the centre tap does not:

    A(w) + A(pi - w) = 2 * 0.5 = 1          for ANY tap values.

Setting w = 0 gives `A(0) + A(fs/2) = 1`: the DC-gain error and the response at
Nyquist are the same number with opposite sign. An equiripple stopband has
|A(fs/2)| = delta, so an UNCONSTRAINED equiripple halfband of this structure
always has DC gain `1 -/+ delta`. That is not a design fault - the identity
forces it.

It matters whenever downstream arithmetic assumes unity gain: a cascade of such
stages drifts, an integer ramp no longer steps by exactly the decimation ratio,
and a full-scale input can clip because the gain is fractionally over one.

Exact unity gain requires `A(fs/2) = 0` - a spectral null at Nyquist - which
costs one alternation of the equiripple solution. Asking for it up front, as
this module does, costs about 0.2 dB of stopband. Designing freely and then
patching the taps to hit the sum costs 3 to 6 dB depending on where the residual
is dumped, because the perturbation is large compared with the stopband level
itself. Hence: constrain, do not patch.

Deterministic - HiGHS plus largest-remainder rounding, no random seeding.
"""

import numpy as np
from scipy.optimize import linprog


def _offsets(a_n_upper: int) -> np.ndarray:
    """Offsets from the centre tap of the a_n_upper/2 unique (folded) taps."""
    return np.array([(a_n_upper - 1) - 2 * j for j in range(a_n_upper // 2)])


def _quantise(a_c_half: np.ndarray, a_data_width: int) -> np.ndarray:
    """Float half-vector -> fixed-point ints whose FULL sum is exactly q/2.

    Largest-remainder rounding: every tap lands within one count of ideal and the
    sum constraint is met exactly rather than approximately.
    """
    q = 1 << (a_data_width - 1)
    v = np.asarray(a_c_half, dtype=float) * q
    base = np.floor(v)
    need = int(round(q / 4 - base.sum()))
    if not 0 <= need <= len(v):
        raise RuntimeError(f"largest-remainder rounding out of range: need={need}")
    order = np.argsort(-(v - base), kind="stable")
    base[order[:need]] += 1
    half = base.astype(np.int64)
    return np.concatenate([half, half[::-1]])


def check_taps(a_taps, a_data_width: int = 16) -> None:
    """Assert the invariants the RTL and any golden model both rely on."""
    q = 1 << (a_data_width - 1)
    t = np.asarray(a_taps, dtype=np.int64)
    assert len(t) % 2 == 0, f"upper-branch tap count must be even, got {len(t)}"
    assert np.array_equal(t, t[::-1]), "taps are not symmetric"
    assert t.sum() == q // 2, f"tap sum is {t.sum()}, must be exactly {q // 2}"
    assert np.all((t >= -q) & (t < q)), "a tap does not fit the coefficient width"


def design_unity_dc(
    a_n_upper_taps: int,
    a_fs: float,
    a_fpass: float,
    a_fstop: float,
    a_data_width: int = 16,
    a_n_grid: int = None,
) -> np.ndarray:
    """Upper-branch taps, fixed-point ints, summing to exactly q/2 (unity DC gain).

    a_n_upper_taps -- number of non-centre taps (even). The full prototype is
                      2*a_n_upper_taps - 1 long and costs a_n_upper_taps/2
                      multiplies per channel.
    a_fs           -- this stage's INPUT rate (it decimates by 2).
    a_fpass/a_fstop-- band edges. A halfband requires a_fpass + a_fstop = a_fs/2.
    """
    u = int(a_n_upper_taps)
    if u < 2 or u % 2:
        raise ValueError(f"a_n_upper_taps must be even and >= 2, got {a_n_upper_taps}")
    if not np.isclose(a_fpass + a_fstop, a_fs / 2, rtol=1e-6):
        raise ValueError(
            f"not a halfband: fpass + fstop = {a_fpass + a_fstop} != fs/2 = {a_fs / 2}"
        )

    n = u // 2
    n_grid = a_n_grid if a_n_grid is not None else max(600, 60 * u)
    f = np.linspace(a_fstop, a_fs / 2, n_grid)
    cos_mat = 2 * np.cos(np.outer(2 * np.pi * f / a_fs, _offsets(u)))

    # variables [c_0 .. c_{n-1}, t]; minimise t subject to
    #   +-(0.5 + cos_mat @ c) <= t    peak stopband magnitude
    #   sum(c) = 0.25                 => full non-centre sum 0.5 => A(fs/2) = 0
    ones = np.ones((n_grid, 1))
    res = linprog(
        np.concatenate([np.zeros(n), [1.0]]),
        A_ub=np.vstack([np.hstack([cos_mat, -ones]), np.hstack([-cos_mat, -ones])]),
        b_ub=np.concatenate([np.full(n_grid, -0.5), np.full(n_grid, 0.5)]),
        A_eq=np.hstack([np.ones((1, n)), [[0.0]]]),
        b_eq=[0.25],
        bounds=[(None, None)] * n + [(0, None)],
        method="highs",
    )
    if not res.success:
        raise RuntimeError(f"LP failed for u={u}, fs={a_fs}: {res.message}")

    taps = _quantise(res.x[:n], a_data_width)
    check_taps(taps, a_data_width)
    return taps


def amplitude(a_taps, a_fs: float, a_f, a_data_width: int = 16) -> np.ndarray:
    """Zero-phase amplitude response A(f) of the full prototype."""
    q = 1 << (a_data_width - 1)
    c = np.asarray(a_taps, dtype=float) / q
    w = 2 * np.pi * np.asarray(a_f, dtype=float) / a_fs
    return 0.5 + 2 * (np.cos(np.outer(w, _offsets(len(a_taps)))) @ c[: len(a_taps) // 2])
