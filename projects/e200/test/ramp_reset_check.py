"""Checkers for the fmcw_core "ramp-reset" VUnit test (I5 3.4 "Ramp reset").

Lives next to run.py so run.py only registers the config. Imported by run.py
after it has put ../scripts on sys.path (decimate_reference lives there).
"""

from pathlib import Path

from decimate_reference import decimate_chain_checker


def _parse_ramp_capture(output_path: str):
    """Local reader for output_data.txt ("re im sync" rows, one per
    o_adc_valid strobe - the layout every dechirp-mode capture uses). Not
    decimate_reference._read_output: this test only needs the I channel and
    the sync column, and that module's file-format helpers are a private
    implementation detail of decimate_chain_checker, not a shared API.
    """
    vals, sync = [], []
    for line in (Path(output_path) / "output_data.txt").read_text().splitlines():
        parts = line.split()
        bits = parts[0]
        v = int(bits, 2)
        if v & (1 << (len(bits) - 1)):
            v -= 1 << len(bits)
        vals.append(v)
        sync.append(1 if len(parts) > 2 and parts[2] == "1" else 0)
    return vals, sync


def ramp_reset_post_check(chirp_len: int, k: int):
    """Two checks on the two-section capture (passthrough then decimated,
    same layout as decimate-chain):

    1. Passthrough: the raw ramp mux output must read exactly 0 on the
       sample where o_dma_sync rises (the period-tagged sample) and exactly
       one more than its predecessor on every OTHER sample. This is the
       direct test of w_ramp_value/w_ramp_restart - a registered instead of
       combinational ramp value passes the step-of-1 part almost
       everywhere and fails only the value-at-the-tag part, landing 0 one
       sample late.
    2. Decimated: reused decimate_chain_checker (it is generic over what
       feeds the decimator - i_tag/i_data/i_valid are r_mux_adc_* regardless
       of which mux branch drives them, so it does not care that the source
       is the ramp mux instead of the dechirped IF) against the SAME
       passthrough capture as its reference input, exactly like the
       decimate-chain test does for the dechirped IF. A hand-rolled "step is
       8 except exactly at the tag" rule was tried and rejected: an offline
       probe of decimate_golden on a WRAPPING ramp (this signal genuinely
       resets to 0 every leg, unlike decimate_reference.test_c's monotonic
       np.arange ramp, which never wraps) shows the un-cleared filter
       history leaves several samples of real, non-"+8" transient after
       every tag - e.g. diffs of 6, 11, 3, 17, -7 before settling back to a
       clean +8 - so only the golden model actually knows the right answer
       there.
    """
    chain_check = decimate_chain_checker().post_check_wrapper(
        chirp_len=chirp_len, triangle_en=False, k=k
    )

    def post_check(output_path: str) -> bool:
        vals, sync = _parse_ramp_capture(output_path)
        n_pass = (k + 1) * chirp_len
        ok = True
        n_edges = 0
        for i in range(1, n_pass):
            if sync[i] == 1 and sync[i - 1] == 0:
                n_edges += 1
                if vals[i] != 0:
                    print(
                        f"ramp-reset: passthrough sample {i} on the "
                        f"o_dma_sync tag rise = {vals[i]}, expected 0"
                    )
                    ok = False
            elif vals[i] != vals[i - 1] + 1:
                print(
                    f"ramp-reset: passthrough sample {i} = {vals[i]}, "
                    f"expected {vals[i - 1] + 1} (prev + 1, not on a tag rise)"
                )
                ok = False
        if n_edges == 0:
            print("ramp-reset: no o_dma_sync tag rise seen in the passthrough section")
            ok = False

        return chain_check(output_path) and ok

    return post_check
