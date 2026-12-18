#!/usr/bin/env python3
"""
puf_analysis.py - statistical analysis + report for the PUF security chip.

Input : one or more campaign_data/ folders written by pynq/puf_campaign.py
        (one per board, or already merged), or the simulation CSV
        (sim/puf_char.csv) with --sim-csv.
Output: <out>/report.md, <out>/summary.json and <out>/fig_*.png

  python3 scripts/puf_analysis.py board1/campaign_data board2/campaign_data -o report
  python3 scripts/puf_analysis.py --sim-csv sim/puf_char.csv -o report_sim
  python3 scripts/puf_analysis.py --selftest          # checks the estimators

What it computes (ideal values in brackets)
  PUF   uniformity [50 %], uniqueness = inter-chip HD [50 %], bit-aliasing [50 %],
        reliability = 100 % - intra-chip HD vs enrollment [100 %], per condition
        and versus measured die temperature; stable-pair (key) bit error rate;
        key failure probability through the error-correcting code
        (--nb 0xB1 = BCH(255,131) t=18, the default; --nb 14 = Hamming(15,11) x 14
        for data from the earlier Hamming bitstreams);
        identification FAR/FRR/EER; RO frequency spread, noise and temperature
        coefficient; response autocorrelation.
  BOOT  success rate with exact (Clopper-Pearson) 95 % interval, corrected
        bits (BCH) or blocks (Hamming) per boot, versus temperature.
  TRNG  raw samples: bias, autocorrelation, Markov transitions, run lengths,
        min-entropy with Python versions of the SP 800-90B MCV and Markov
        estimators, restart sanity test; conditioned output: SP 800-22
        frequency, block frequency, runs, longest run, cusum, approximate
        entropy (proportion of passing 1 Mbit sequences).
        The official numbers must come from NIST's tools (commands printed).
  SENSOR false-alarm rate (Poisson 95 % upper bound), clock-step detection rate.
  TIME  cycles per command -> microseconds.
Needs numpy; matplotlib for figures; scipy improves the exact intervals.
"""
import argparse
import csv
import glob
import json
import math
import os
import sys
import zlib
from collections import defaultdict

import numpy as np

try:
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
except ImportError:                       # figures are skipped
    plt = None
try:
    from scipy import special as sps
    from scipy import stats as sst
except ImportError:
    sps = sst = None


# ===================================================================== small stats helpers
def mean_ci(x, conf=0.95):
    """mean, sd, half-width of the t-interval (normal if scipy is missing)."""
    x = np.asarray(x, float)
    x = x[~np.isnan(x)]
    n = len(x)
    if n == 0:
        return float("nan"), float("nan"), float("nan")
    m = float(x.mean())
    if n == 1:
        return m, 0.0, float("nan")
    sd = float(x.std(ddof=1))
    q = sst.t.ppf(0.5 + conf / 2, n - 1) if sst else 1.96
    return m, sd, float(q * sd / math.sqrt(n))


def clopper_pearson(k, n, conf=0.95):
    if n == 0:
        return float("nan"), float("nan")
    a = 1 - conf
    if sst:
        lo = 0.0 if k == 0 else float(sst.beta.ppf(a / 2, k, n - k + 1))
        hi = 1.0 if k == n else float(sst.beta.ppf(1 - a / 2, k + 1, n - k))
        return lo, hi
    # Wilson score interval as a fallback
    z = 1.96
    p = k / n
    c = (p + z * z / (2 * n)) / (1 + z * z / n)
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / (1 + z * z / n)
    return max(0.0, c - h), min(1.0, c + h)


def poisson_upper(k, conf=0.95):
    """Upper confidence bound on the expected count for k observed events."""
    if sst:
        return float(sst.chi2.ppf(conf, 2 * (k + 1)) / 2)
    return [3.0, 4.74, 6.30, 7.75, 9.15][k] if k < 5 else k + 1.96 * math.sqrt(k) + 2


def igamc(a, x):
    if sps is not None:
        return float(sps.gammaincc(a, x))
    # series / continued fraction (Numerical Recipes)
    if x < a + 1:
        s, t, k = 1.0 / a, 1.0 / a, a
        for _ in range(500):
            k += 1
            t *= x / k
            s += t
        return 1.0 - s * math.exp(-x + a * math.log(x) - math.lgamma(a))
    b, c, d = x + 1 - a, 1e300, 1 / (x + 1 - a)
    h = d
    for i in range(1, 500):
        an = -i * (i - a)
        b += 2
        d = an * d + b
        d = 1e-300 if abs(d) < 1e-300 else d
        c = b + an / c
        c = 1e-300 if abs(c) < 1e-300 else c
        d = 1 / d
        h *= d * c
    return math.exp(-x + a * math.log(x) - math.lgamma(a)) * h


def binom_isf(alpha, n, p):
    """smallest U with P(X >= U) <= alpha, X ~ Bin(n, p)."""
    if sst:
        return int(sst.binom.isf(alpha, n, p)) + 1
    mu, sd = n * p, math.sqrt(n * p * (1 - p))
    return int(math.ceil(mu + 4.75 * sd))


def sci(x):
    if x is None or math.isnan(x):
        return "-"
    if x == 0:
        return "0"
    return "< 1e-12" if x < 1e-12 else f"{x:.1e}"


def fmt(x, nd=2):
    if x is None or (isinstance(x, float) and math.isnan(x)):
        return "-"
    return f"{x:.{nd}f}"


# ===================================================================== SP 800-90B (Python)
def mcv_entropy(s):
    """SP 800-90B 6.3.1 most common value estimate (min-entropy per sample)."""
    s = np.asarray(s, np.uint8)
    L = len(s)
    p = max(np.bincount(s, minlength=2)) / L
    pu = min(1.0, p + 2.576 * math.sqrt(p * (1 - p) / (L - 1)))
    return -math.log2(pu)


def markov_entropy(s):
    """SP 800-90B 6.3.3 Markov estimate for binary samples."""
    s = np.asarray(s, np.uint8)
    L = len(s)
    alpha = min(0.99 ** 4, 0.99 ** 2)
    eps = math.sqrt(math.log(1 / (1 - alpha)) / (2 * L))
    o1 = int(s.sum())
    P = [min(1.0, (L - o1) / L + eps), min(1.0, o1 / L + eps)]
    a, b = s[:-1], s[1:]
    T = np.zeros((2, 2))
    for i in (0, 1):
        oi = int((a == i).sum())
        if oi == 0:
            T[i] = [1.0, 1.0]
            continue
        ei = math.sqrt(math.log(1 / (1 - alpha)) / (2 * oi))
        for j in (0, 1):
            T[i, j] = min(1.0, int(((a == i) & (b == j)).sum()) / oi + ei)
    # most likely 128-sample sequence (dynamic programming over the last value)
    lp = np.log2(np.maximum(P, 1e-300))
    lt = np.log2(np.maximum(T, 1e-300))
    for _ in range(127):
        lp = np.array([max(lp[0] + lt[0, j], lp[1] + lt[1, j]) for j in (0, 1)])
    return min(-float(lp.max()) / 128, 1.0)


def restart_sanity(rows, h):
    """SP 800-90B 3.1.4.3 sanity check on the restart matrix (row + column)."""
    M = np.asarray(rows, np.uint8)
    r, c = M.shape
    p = 2 ** (-h)
    alpha = 0.01 / (r + c)
    U = binom_isf(alpha, c, p)
    row_max = max(max(np.bincount(x, minlength=2)) for x in M)
    col_max = max(max(np.bincount(x, minlength=2)) for x in M.T)
    return dict(rows=r, cols=c, cutoff=U, row_max=int(row_max), col_max=int(col_max),
                passed=bool(row_max < U and col_max < U),
                row_mcv=min(mcv_entropy(M.reshape(-1)), 1.0),
                col_mcv=min(mcv_entropy(M.T.reshape(-1)), 1.0))


# ===================================================================== SP 800-22 subset
def runs_test(e):
    e = np.asarray(e, np.int8)
    n = len(e)
    p = e.mean()
    if abs(p - 0.5) >= 2 / math.sqrt(n):
        return 0.0
    V = 1 + int((e[1:] != e[:-1]).sum())
    return math.erfc(abs(V - 2 * n * p * (1 - p)) / (2 * math.sqrt(2 * n) * p * (1 - p)))


def cusum_test(e):
    """SP 800-22 cumulative sums, forward mode."""
    x = 2 * np.asarray(e, np.int64) - 1
    n = len(x)
    z = int(np.abs(np.cumsum(x)).max())
    s1 = sum(_phi((4 * k + 1) * z / math.sqrt(n)) - _phi((4 * k - 1) * z / math.sqrt(n))
             for k in range(math.floor((-n / z + 1) / 4), math.floor((n / z - 1) / 4) + 1))
    s2 = sum(_phi((4 * k + 3) * z / math.sqrt(n)) - _phi((4 * k + 1) * z / math.sqrt(n))
             for k in range(math.floor((-n / z - 3) / 4), math.floor((n / z - 1) / 4) + 1))
    return max(0.0, min(1.0, 1 - s1 + s2))


def sts_tests(bits):
    """p-values of six SP 800-22 tests for one sequence of 0/1."""
    e = np.asarray(bits, np.int8)
    n = len(e)
    out = {}
    x = 2 * e.astype(np.int64) - 1
    S = x.sum()
    out["frequency"] = math.erfc(abs(S) / math.sqrt(n) / math.sqrt(2))
    M = 128
    N = n // M
    pi = e[:N * M].reshape(N, M).mean(1)
    out["block_frequency"] = igamc(N / 2, 4 * M * float(((pi - 0.5) ** 2).sum()) / 2)
    out["runs"] = runs_test(e)
    # longest run of ones, M = 10000 (n >= 750000)
    M, K = 10000, 6
    pis = [0.0882, 0.2092, 0.2483, 0.1933, 0.1208, 0.0675, 0.0727]
    N = n // M
    v = np.zeros(K + 1)
    for blk in e[:N * M].reshape(N, M):
        d = np.diff(np.concatenate(([0], blk, [0])))
        lr = int((np.where(d == -1)[0] - np.where(d == 1)[0]).max()) if blk.any() else 0
        v[min(max(lr, 10), 16) - 10] += 1
    chi = float(((v - N * np.array(pis)) ** 2 / (N * np.array(pis))).sum())
    out["longest_run"] = igamc(K / 2, chi / 2)
    out["cusum"] = cusum_test(e)
    # approximate entropy, m = 10
    m = 10

    def phi_m(mm):
        if mm == 0:
            return 0.0
        ext = np.concatenate((e, e[:mm - 1])).astype(np.int64)
        w = np.zeros(n, np.int64)
        for i in range(mm):
            w = (w << 1) | ext[i:i + n]
        c = np.bincount(w, minlength=2 ** mm) / n
        c = c[c > 0]
        return float((c * np.log(c)).sum())
    ap = phi_m(m) - phi_m(m + 1)
    out["approx_entropy"] = igamc(2 ** (m - 1), 2 * n * (math.log(2) - ap) / 2)
    return out


def _phi(x):
    return 0.5 * math.erfc(-x / math.sqrt(2))


# ===================================================================== loading
def load_campaign(dirs):
    D = dict(puf=[], boot=[], trng_meta=[], sensor_idle=[], sensor_clock=[], timing=[],
             raw_files=[], restart_files=[], rand_files=[], helpers={}, vivado={})
    for d in dirs:
        for key, name in (("puf", "puf_raw.csv"), ("boot", "boot.csv"), ("trng_meta", "trng_meta.csv"),
                          ("sensor_idle", "sensor_idle.csv"), ("sensor_clock", "sensor_clock.csv"),
                          ("timing", "timing.csv")):
            p = os.path.join(d, name)
            if os.path.exists(p):
                D[key] += list(csv.DictReader(open(p)))
        D["raw_files"] += sorted(glob.glob(os.path.join(d, "trng_raw_board*.bin")))
        D["restart_files"] += sorted(glob.glob(os.path.join(d, "trng_restart_board*.bin")))
        D["rand_files"] += sorted(glob.glob(os.path.join(d, "rand_board*.bin")))
        for h in glob.glob(os.path.join(d, "helper_board*.json")):
            D["helpers"][os.path.basename(h)] = json.load(open(h))
        for v in ("utilization.txt", "power.txt", "timing.txt"):
            p = os.path.join(d, v)
            if os.path.exists(p):
                D["vivado"][v] = open(p, errors="replace").read()
    return D


def load_sim_csv(path):
    """sim/puf_char.csv (chip,cond,pair,cntA,cntB) -> campaign rows.
    Conditions of tb_puf_stats.v: ref, repeat, t+30, t+60, vdd-10% (25 C nominal)."""
    temp = {"ref": 25, "repeat": 25, "t+30": 55, "t+60": 85, "vdd-10%": 25}
    rows = []
    for r in csv.DictReader(open(path)):
        rows.append(dict(board=r["chip"], cond=r["cond"], rep="0", temp_c=str(temp.get(r["cond"], 25)),
                         vccint_v="0.9" if r["cond"].startswith("vdd") else "1.0", window="1024",
                         pair=r["pair"], cntA=r["cntA"], cntB=r["cntB"], mock="0"))
    return rows


# ===================================================================== PUF analysis
def puf_analysis(rows, keep, nb, fclk, R, figs, out):
    if not rows:
        return
    boards = sorted({r["board"] for r in rows}, key=lambda b: int(b) if b.isdigit() else b)
    npair = 1 + max(int(r["pair"]) for r in rows)
    # meas[(board, cond, rep)] = (A[npair], B[npair], temp, vcc)
    tmp = defaultdict(lambda: [np.zeros(npair), np.zeros(npair), [], [], 0])
    for r in rows:
        k = (r["board"], r["cond"], int(r["rep"]))
        t = tmp[k]
        i = int(r["pair"])
        t[0][i], t[1][i] = float(r["cntA"]), float(r["cntB"])
        t[2].append(float(r["temp_c"]) if r["temp_c"] not in ("", "nan") else float("nan"))
        t[3].append(float(r["vccint_v"]) if r.get("vccint_v") not in (None, "", "nan") else float("nan"))
        t[4] = int(r.get("window") or 0)
    meas = {k: (v[0], v[1], float(np.nanmean(v[2])) if v[2] else float("nan"),
                float(np.nanmean(v[3])) if v[3] else float("nan"), v[4]) for k, v in tmp.items()}
    conds = sorted({k[1] for k in meas}, key=lambda c: (c != "ref", c))
    nkeep = int(round(keep * npair))
    bch = (nb == 0xB1)                       # code id as the chip reports it in PARAMS
    nraw = 255 if bch else 15 * nb

    ref = {}            # enrollment = first 'ref' repetition (what the chip does at ENROLL)
    for b in boards:
        reps = sorted(k[2] for k in meas if k[0] == b and k[1] == "ref")
        if not reps:
            continue
        A, B, *_ = meas[(b, "ref", reps[0])]
        bits = (A > B).astype(np.uint8)
        d = np.abs(A - B)
        thr = float(np.sort(d)[::-1][nkeep - 1])     # as calibrate_threshold(): keep-th largest
        stable = d >= thr                              # as ENROLL: |A-B| >= threshold (ties kept)
        sel = np.where(stable)[0][:nraw]               # bits used by the key, in pair order
        if len(sel) < nraw:                            # the chip would refuse ENROLL (FEW_STABLE)
            print(f"WARNING: board {b}: only {len(sel)} stable pairs, the code needs {nraw} "
                  f"(raise --keep, or use --nb 14 for Hamming data)", file=sys.stderr)
        ref[b] = dict(bits=bits, stable=stable, sel=sel, thr=thr)
    boards = [b for b in boards if b in ref]
    S = R["puf"] = dict(boards=len(boards), pairs=npair, keep_fraction=keep, key_bits=nraw,
                        stable_pairs_min=int(min(ref[b]["stable"].sum() for b in boards)), conditions={})

    # uniformity
    uni = [100 * ref[b]["bits"].mean() for b in boards]
    m, sd, h = mean_ci(uni)
    S["uniformity_pct"] = dict(mean=m, sd=sd, ci95=h, per_board=dict(zip(boards, uni)))
    # uniqueness + bit-aliasing
    if len(boards) > 1:
        hd = [100 * np.mean(ref[a]["bits"] != ref[b]["bits"]) for i, a in enumerate(boards) for b in boards[i + 1:]]
        m, sd, h = mean_ci(hd)
        S["uniqueness_pct"] = dict(mean=m, sd=sd, ci95=h, min=min(hd), max=max(hd), n_pairs=len(hd),
                                   ideal_sd=100 * math.sqrt(0.25 / npair))
        ali = 100 * np.mean([ref[b]["bits"] for b in boards], axis=0)
        S["bit_aliasing_pct"] = dict(mean=float(ali.mean()), sd=float(ali.std()))
        pa = ali / 100
        S["puf_min_entropy_per_bit"] = float(np.mean(-np.log2(np.maximum(pa, 1 - pa))))
    else:
        hd, ali = [], None

    # reliability per condition (intra-HD against enrollment)
    intra_all = []
    per_bit_err = defaultdict(lambda: defaultdict(lambda: [0, 0]))   # cond -> board -> [errors[sel], n]
    temp_pts = []
    for cond in conds:
        fr_all, fr_st, temps, blockfails, n_reps = [], [], [], 0, 0
        for b in boards:
            reps = sorted(k[2] for k in meas if k[0] == b and k[1] == cond)
            if cond == "ref":
                reps = reps[1:]                    # rep 0 is the enrollment itself
            pe = per_bit_err[cond][b]
            for rp in reps:
                A, B, T, V, _ = meas[(b, cond, rp)]
                bits = (A > B).astype(np.uint8)
                err = bits != ref[b]["bits"]
                fa = 100 * err.mean()
                fs = 100 * err[ref[b]["stable"]].mean()
                fr_all.append(fa); fr_st.append(fs); temps.append(T)
                intra_all.append(fa)
                temp_pts.append((T, fa, fs, b, cond))
                es = err[ref[b]["sel"]].astype(int)
                pe[0] = es if isinstance(pe[0], int) else pe[0] + es
                pe[1] += 1
                if bch:
                    blockfails += int(es.sum() > 18)
                else:
                    blockfails += int(any(es[15 * k:15 * k + 15].sum() > 1 for k in range(nb)))
                n_reps += 1
        if not fr_all:
            continue
        S["conditions"][cond] = dict(
            measurements=len(fr_all), temp_c_mean=float(np.nanmean(temps)) if temps else float("nan"),
            temp_c_min=float(np.nanmin(temps)), temp_c_max=float(np.nanmax(temps)),
            intra_hd_all_pct=mean_ci(fr_all)[0], intra_hd_all_max=max(fr_all),
            reliability_all_pct=100 - mean_ci(fr_all)[0],
            intra_hd_stable_pct=mean_ci(fr_st)[0], intra_hd_stable_max=max(fr_st),
            reliability_stable_pct=100 - mean_ci(fr_st)[0],
            key_failures_observed=blockfails, key_trials=n_reps)

    # key failure probability through the code (BCH: more than 18 of 255 bits
    # wrong; Hamming: any 15-bit block with more than one bit wrong)
    #   mle  : each key bit with its own measured error rate (errors / reps)
    #   ub95 : all key bits at the 95 % upper bound of the pooled error rate
    #          (Clopper-Pearson) - the honest bound when few errors were seen
    def key_fail(p):
        if bch:
            dist = np.array([1.0])
            for qi in p[:255]:
                dist = np.convolve(dist, [1 - qi, qi])
            return float(max(0.0, 1 - dist[:19].sum()))
        ok = 1.0
        for k in range(nb):
            dist = np.array([1.0])
            for qi in p[15 * k:15 * k + 15]:
                dist = np.convolve(dist, [1 - qi, qi])
            ok *= dist[0] + dist[1]
        return 1 - ok
    kf = {}
    for cond, per_b in per_bit_err.items():
        mle, ub, pooled = 0.0, 0.0, 0.0
        for b, (errs, n) in per_b.items():
            if n == 0:
                continue
            e = np.asarray(errs, float)
            mle = max(mle, key_fail(e / n))
            k_, N_ = int(e.sum()), n * len(e)
            pu = clopper_pearson(k_, N_)[1]
            pooled = max(pooled, k_ / N_)
            ub = max(ub, key_fail(np.full(len(e), pu)))
        kf[cond] = dict(mle=mle, ub95=ub, key_bit_error_rate=pooled)
    S["key_failure_model"] = kf

    # identification: intra vs inter
    if hd:
        mi, si = np.mean(intra_all), np.std(intra_all) + 1e-9
        me, se = np.mean(hd), np.std(hd) + 1e-9
        ts = np.linspace(0, 50, 5001)
        far = np.array([_phi((t - me) / se) for t in ts])
        frr = np.array([1 - _phi((t - mi) / si) for t in ts])
        i = int(np.argmin(np.abs(far - frr)))
        S["identification"] = dict(intra_mean=mi, intra_sd=si, inter_mean=me, inter_sd=se,
                                   threshold_pct=float(ts[i]), eer=float((far[i] + frr[i]) / 2),
                                   gap_sd=float((me - mi) / math.sqrt(si ** 2 + se ** 2)))

    # RO frequency statistics
    fq = {}
    for b in boards:
        reps = sorted(k[2] for k in meas if k[0] == b and k[1] == "ref")
        A0, B0, _, _, win = meas[(b, "ref", reps[0])]
        allc = np.concatenate([A0, B0])
        f_mhz = allc / (win / fclk) if win else allc * float("nan")
        noise = float("nan")
        if len(reps) > 2:
            st = np.std([meas[(b, "ref", r)][0] - meas[(b, "ref", r)][1] for r in reps], axis=0, ddof=1)
            noise = float(np.median(st))
        tc = float("nan")
        ks = [k for k in meas if k[0] == b]
        vs = np.array([meas[k][3] for k in ks], float)
        vmed = np.nanmedian(vs) if np.any(~np.isnan(vs)) else float("nan")
        pts = [(meas[k][2], np.mean(np.concatenate(meas[k][:2]))) for k, v in zip(ks, vs)
               if math.isnan(vmed) or math.isnan(v) or abs(v - vmed) < 0.02 * vmed]   # nominal supply only
        pts = [(t, c) for t, c in pts if not math.isnan(t)]
        if len(pts) > 3 and np.ptp([t for t, _ in pts]) > 3:
            t_, c_ = np.array(pts).T
            slope = np.polyfit(t_, c_, 1)[0]
            tc = float(100 * slope / c_.mean())
        fq[b] = dict(f_mean_mhz=float(np.mean(f_mhz)), spread_pct=float(100 * np.std(allc) / np.mean(allc)),
                     noise_counts=noise, diff_median_counts=float(np.median(np.abs(A0 - B0))),
                     threshold_counts=ref[b]["thr"], tempco_pct_per_c=tc, window=win)
    S["frequency"] = fq

    # response autocorrelation (spatial structure)
    ac = []
    for b in boards:
        x = ref[b]["bits"].astype(float) - ref[b]["bits"].mean()
        ac.append([float(np.dot(x[:-k], x[k:]) / (np.dot(x, x) + 1e-12)) for k in range(1, 9)])
    S["response_autocorr_lag1_8"] = list(np.mean(ac, axis=0))
    S["autocorr_bound"] = 1.96 / math.sqrt(npair)

    if plt is None:
        return
    # figures
    fig, ax = plt.subplots(figsize=(7, 4))
    bins = np.linspace(0, 60, 121)
    ax.hist(intra_all, bins=bins, alpha=0.75, label=f"intra-chip HD (same chip re-measured, n={len(intra_all)})")
    if hd:
        ax.hist(hd, bins=bins, alpha=0.75, label=f"inter-chip HD (two different chips, n={len(hd)})")
    ax.set_xlabel(f"Hamming distance (% of {npair} response bits)")
    ax.set_ylabel("count")
    ax.set_title("Reliability vs uniqueness")
    ax.legend()
    fig.tight_layout(); fig.savefig(os.path.join(out, "fig_intra_inter_hd.png"), dpi=150); plt.close(fig)
    figs.append(("fig_intra_inter_hd.png", "Intra-chip (same chip, re-measured) vs inter-chip (different chips) Hamming distance."))

    if temp_pts and not all(math.isnan(t[0]) for t in temp_pts):
        fig, axs = plt.subplots(1, 2, figsize=(10, 4), sharex=True)
        for cond in conds:
            pts = [p for p in temp_pts if p[4] == cond]
            if not pts:
                continue
            T = [p[0] for p in pts]
            axs[0].scatter(T, [p[1] for p in pts], s=10, label=cond)
            axs[1].scatter(T, [p[2] for p in pts], s=10, label=cond)
        axs[0].set_title(f"all {npair} pairs"); axs[1].set_title("stable pairs (used for the key)")
        for ax in axs:
            ax.set_xlabel("die temperature (C)")
            ax.set_ylabel("bit errors vs enrollment (%)")
        axs[0].legend(fontsize=8)
        fig.suptitle("Reliability vs temperature")
        fig.tight_layout()
        fig.savefig(os.path.join(out, "fig_reliability_vs_temp.png"), dpi=150); plt.close(fig)
        figs.append(("fig_reliability_vs_temp.png", "Bit-error rate against the enrollment response versus die temperature."))

    fig, ax = plt.subplots(figsize=(7, 4))
    for b in boards[:8]:
        reps = sorted(k[2] for k in meas if k[0] == b and k[1] == "ref")
        A0, B0, *_ = meas[(b, "ref", reps[0])]
        allc = np.concatenate([A0, B0])
        ax.hist(100 * (allc / allc.mean() - 1), bins=50, histtype="step", label=f"board {b}")
    ax.set_xlabel("RO frequency deviation from board mean (%)")
    ax.set_ylabel("ROs")
    ax.set_title("Ring-oscillator frequency spread")
    ax.legend(fontsize=8); fig.tight_layout()
    fig.savefig(os.path.join(out, "fig_ro_frequency.png"), dpi=150); plt.close(fig)
    figs.append(("fig_ro_frequency.png", "Distribution of the 1024 PUF ring-oscillator frequencies per board."))

    fig, ax = plt.subplots(figsize=(9, 0.4 * len(boards) + 1.2))
    ax.imshow(np.array([ref[b]["bits"] for b in boards]), aspect="auto", cmap="Greys", interpolation="nearest")
    ax.set_yticks(range(len(boards))); ax.set_yticklabels([f"board {b}" for b in boards])
    ax.set_xlabel("pair index"); ax.set_title("Enrollment responses (black = 1)")
    fig.tight_layout(); fig.savefig(os.path.join(out, "fig_responses.png"), dpi=150); plt.close(fig)
    figs.append(("fig_responses.png", "Enrollment response of every board (rows) - should look like noise."))

    if ali is not None:
        fig, ax = plt.subplots(figsize=(7, 3.5))
        ax.hist(ali, bins=len(boards) + 1)
        ax.set_xlabel("boards answering 1 for this pair (%)"); ax.set_ylabel("pairs")
        ax.set_title("Bit-aliasing"); fig.tight_layout()
        fig.savefig(os.path.join(out, "fig_bit_aliasing.png"), dpi=150); plt.close(fig)
        figs.append(("fig_bit_aliasing.png", "Bit-aliasing: per pair, the share of boards that answer 1."))


# ===================================================================== BOOT
def boot_analysis(rows, R, figs, out):
    if not rows:
        return
    n = len(rows)
    ok = sum(int(r["ok"]) for r in rows)
    lo, hi = clopper_pearson(n - ok, n)
    corr = [int(r["corrected_blocks"]) for r in rows if r["corrected_blocks"] not in ("", None)]
    T = [float(r["temp_c"]) for r in rows if r["temp_c"] not in ("", "nan")]
    R["boot"] = dict(trials=n, successes=ok, failures=n - ok, failure_rate=(n - ok) / n,
                     failure_ci95=[lo, hi], corrected_blocks_mean=float(np.mean(corr)) if corr else None,
                     corrected_blocks_max=max(corr) if corr else None,
                     corrected_hist={str(k): corr.count(k) for k in sorted(set(corr))},
                     temp_range=[min(T), max(T)] if T else None,
                     boards=sorted({r["board"] for r in rows}))
    if plt and corr:
        fig, ax = plt.subplots(figsize=(6, 3.5))
        ax.hist(corr, bins=np.arange(-0.5, max(corr) + 1.5, 1))
        nb = R.get("code_nb", 0xB1)
        ax.set_xlabel("bits corrected by BCH (limit 18)" if nb == 0xB1 else f"Hamming blocks with a corrected error (of {nb})")
        ax.set_ylabel("boots")
        ax.set_title(f"Error correction per power-up ({n} boots)")
        fig.tight_layout(); fig.savefig(os.path.join(out, "fig_boot_corrections.png"), dpi=150); plt.close(fig)
        figs.append(("fig_boot_corrections.png", "How many of the 14 code blocks needed a correction at each power-up."))


# ===================================================================== TRNG
def trng_analysis(D, R, figs, out, max_files=4):
    T = R["trng"] = dict(raw=[], restart=[], conditioned=None)
    hmin_all = []
    for p in D["raw_files"][:max_files]:
        s = np.frombuffer(open(p, "rb").read(), np.uint8)
        if s.max() > 1:                                  # packed bytes -> bits (LSB first)
            s = np.unpackbits(s, bitorder="little")
        n = len(s)
        ones = float(s.mean())
        lo, hi = clopper_pearson(int(s.sum()), n)
        x = s.astype(float) - ones
        ac = [float(np.dot(x[:-k], x[k:]) / np.dot(x, x)) for k in range(1, 33)]
        a, b = s[:-1], s[1:]
        p10 = float(b[a == 0].mean()); p11 = float(b[a == 1].mean())
        d = np.diff(np.concatenate(([2], s, [2])).astype(np.int8))
        edges = np.where(d != 0)[0]
        runs = np.diff(edges)
        h_mcv, h_mkv = mcv_entropy(s), markov_entropy(s)
        hmin_all.append(min(h_mcv, h_mkv))
        comp = len(zlib.compress(np.packbits(s).tobytes(), 9)) / (n / 8)
        T["raw"].append(dict(file=os.path.basename(p), samples=n, ones=ones, ones_ci95=[lo, hi],
                             autocorr_max_abs=float(np.max(np.abs(ac))), autocorr_bound=1.96 / math.sqrt(n),
                             autocorr_lag1_4=ac[:4], p_1_after_0=p10, p_1_after_1=p11,
                             mean_run=float(runs.mean()), max_run=int(runs.max()),
                             h_mcv=h_mcv, h_markov=h_mkv, zlib_ratio=comp))
        if plt and len(T["raw"]) == 1:
            fig, axs = plt.subplots(1, 2, figsize=(10, 3.6))
            axs[0].stem(range(1, 33), ac)
            axs[0].axhline(1.96 / math.sqrt(n), ls="--", c="r"); axs[0].axhline(-1.96 / math.sqrt(n), ls="--", c="r")
            axs[0].set_xlabel("lag (samples)"); axs[0].set_title("Raw TRNG autocorrelation")
            L = np.arange(1, 16)
            obs = np.array([np.mean(runs == k) for k in L])
            axs[1].semilogy(L, obs, "o", label="measured")
            axs[1].semilogy(L, 0.5 ** L, "-", label="ideal 2^-k")
            axs[1].set_xlabel("run length"); axs[1].set_ylabel("fraction of runs")
            axs[1].set_title("Run-length distribution"); axs[1].legend()
            fig.tight_layout(); fig.savefig(os.path.join(out, "fig_trng_raw.png"), dpi=150); plt.close(fig)
            figs.append(("fig_trng_raw.png", "Raw TRNG samples: autocorrelation (dashed = 95 % noise band) and run lengths."))
    h_i = min(hmin_all) if hmin_all else 0.5
    for p in D["restart_files"][:max_files]:
        s = np.frombuffer(open(p, "rb").read(), np.uint8)
        rows = s[:len(s) // 1000 * 1000].reshape(-1, 1000)
        r = restart_sanity(rows, h_i)
        r["file"] = os.path.basename(p)
        r["h_initial"] = h_i
        T["restart"].append(r)
    if D["rand_files"]:
        bits = np.concatenate([np.unpackbits(np.frombuffer(open(p, "rb").read(), np.uint8))
                               for p in D["rand_files"]])
        nseq = len(bits) // 1_000_000
        if nseq >= 1:
            pv = defaultdict(list)
            for i in range(nseq):
                for k, v in sts_tests(bits[i * 1_000_000:(i + 1) * 1_000_000]).items():
                    pv[k].append(v)
            ph = 0.99
            band = 3 * math.sqrt(ph * (1 - ph) / nseq)
            res = {}
            for k, v in pv.items():
                prop = float(np.mean(np.array(v) >= 0.01))
                uni = None
                if nseq >= 55:
                    cnt = np.histogram(v, bins=10, range=(0, 1))[0]
                    chi = float(((cnt - nseq / 10) ** 2 / (nseq / 10)).sum())
                    uni = igamc(9 / 2, chi / 2)
                res[k] = dict(pass_proportion=prop, min_ok=ph - band, ok=bool(prop >= ph - band),
                              pvalue_uniformity=uni)
            T["conditioned"] = dict(sequences=nseq, bits=int(len(bits)), tests=res)


# ===================================================================== SENSOR, TIMING, VIVADO
def sensor_analysis(D, R):
    S = R["sensor"] = {}
    idle = D["sensor_idle"]
    if idle:
        per = defaultdict(list)
        for r in idle:
            per[r["board"]].append(r)
        hours, alarms, T = 0.0, 0, []
        for b, rs in per.items():
            hours += max(float(r["elapsed_s"]) for r in rs) / 3600
            alarms += sum(int(r["tamper"]) for r in rs)
            T += [float(r["temp_c"]) for r in rs if r["temp_c"] not in ("", "nan")]
        S["idle"] = dict(hours=hours, false_alarms=alarms,
                         rate_per_hour=alarms / hours if hours else None,
                         upper95_per_hour=poisson_upper(alarms) / hours if hours else None,
                         temp_range=[min(T), max(T)] if T else None)
    clk = D["sensor_clock"]
    if clk:
        g = defaultdict(lambda: [0, 0, 0])
        for r in clk:
            k = round(float(r["f_actual_mhz"]), 1)
            g[k][0] += 1; g[k][1] += int(r["detected"]); g[k][2] += int(r["key_wiped"])
        S["clock_steps"] = {f"{k:.1f}": dict(step_pct=round(100 * (k - 100) / 100, 1), trials=v[0], detected=v[1],
                                             rate=v[1] / v[0], ci95=clopper_pearson(v[1], v[0]), key_wiped=v[2])
                            for k, v in sorted(g.items())}


def timing_analysis(D, R, fclk):
    g = defaultdict(list)
    w = defaultdict(list)
    for r in D["timing"]:
        g[r["cmd"]].append(int(r["cycles"]))
        if r.get("wall_us"):
            w[r["cmd"]].append(float(r["wall_us"]))
    R["timing"] = {k: dict(n=len(v), cycles_median=float(np.median(v)), us_median=float(np.median(v)) / fclk,
                           cycles_min=min(v), cycles_max=max(v),
                           wall_us_median=float(np.median(w[k])) if w[k] else None) for k, v in g.items()}


def vivado_analysis(D, R):
    V = {}
    u = D["vivado"].get("utilization.txt", "")
    for key, pat in (("lut", r"Slice LUTs"), ("ff", r"Slice Registers"), ("bram", r"Block RAM Tile"),
                     ("slices", r"\| Slice  "), ("dsp", r"DSPs")):
        import re
        m = re.search(pat + r"[^|]*\|\s*([\d.]+)\s*\|[^|]*\|[^|]*\|\s*([\d.]+)\s*\|\s*([\d.]+)", u)
        if m:
            V[key] = dict(used=float(m.group(1)), available=float(m.group(2)), pct=float(m.group(3)))
    import re
    m = re.search(r"Total On-Chip Power \(W\)\s*\|\s*([\d.]+)", D["vivado"].get("power.txt", ""))
    if m:
        V["power_w"] = float(m.group(1))
    m = re.search(r"Dynamic \(W\)\s*\|\s*([\d.]+)", D["vivado"].get("power.txt", ""))
    if m:
        V["dynamic_w"] = float(m.group(1))
    m = re.search(r"WNS\(ns\).*\n.*\n\s*(-?[\d.]+)", D["vivado"].get("timing.txt", ""))
    if m:
        V["wns_ns"] = float(m.group(1))
    if V:
        R["vivado"] = V


# ===================================================================== report
def write_report(R, figs, out, source_note):
    L = ["# PUF security chip - statistical evaluation", "", source_note, ""]
    P = R.get("puf")
    if P:
        L += ["## 1. PUF quality", "",
              f"{P['boards']} board(s), {P['pairs']} RO pairs each; the key uses {P['key_bits']} of the "
              f"{P['stable_pairs_min']}+ pairs above the enrollment threshold (calibrated to keep the top {P['keep_fraction']:.0%}).", "",
              "| Metric | Value | Ideal |", "|---|---|---|"]
        u = P["uniformity_pct"]
        L.append(f"| Uniformity | {fmt(u['mean'])} % (sd {fmt(u['sd'])}, 95 % CI ± {fmt(u['ci95'])}) | 50 % |")
        if "uniqueness_pct" in P:
            q = P["uniqueness_pct"]
            L.append(f"| Uniqueness (inter-chip HD) | {fmt(q['mean'])} % (sd {fmt(q['sd'])}, {q['n_pairs']} board pairs, "
                     f"range {fmt(q['min'])}-{fmt(q['max'])}) | 50 % (sd {fmt(q['ideal_sd'])}) |")
            a = P["bit_aliasing_pct"]
            L.append(f"| Bit-aliasing | {fmt(a['mean'])} % (sd {fmt(a['sd'])}) | 50 % |")
            L.append(f"| Min-entropy per response bit (from aliasing) | {fmt(P['puf_min_entropy_per_bit'], 3)} bit | 1 bit |")
        else:
            L.append("| Uniqueness / bit-aliasing | needs 2 or more boards | 50 % |")
        L += ["", "**Reliability (bit errors against the enrollment measurement)**", "",
              "| Condition | Measurements | Die temp. (C) | All pairs: reliability (worst) | Stable pairs: reliability (worst) | Key failures seen | Key failure prob. (per-bit rates / 95 % bound) |",
              "|---|---|---|---|---|---|---|"]
        for c, v in P["conditions"].items():
            kf = P["key_failure_model"].get(c)
            L.append(f"| {c} | {v['measurements']} | {fmt(v['temp_c_mean'], 1)} ({fmt(v['temp_c_min'], 1)}-{fmt(v['temp_c_max'], 1)}) "
                     f"| {fmt(v['reliability_all_pct'])} % ({fmt(100 - v['intra_hd_all_max'])} %) "
                     f"| {fmt(v['reliability_stable_pct'])} % ({fmt(100 - v['intra_hd_stable_max'])} %) "
                     f"| {v['key_failures_observed']} / {v['key_trials']} | {sci(kf['mle'])} / {sci(kf['ub95'])} |")
        L += ["", "Key failures seen: re-measurements whose key bits would NOT be corrected ("
              + ("more than 18 of the 255 key bits wrong, BCH(255,131)" if R.get("code_nb", 0xB1) == 0xB1
                 else "a 15-bit Hamming block with 2 or more errors") + "). Key failure probability, worst board: (a) every key bit at its own measured error "
              "rate; (b) every key bit at the 95 % upper confidence bound of the pooled key-bit error rate - with "
              "few or no errors observed, (b) is limited by the number of measurements, so more repetitions "
              "lower it.", ""]
        if "identification" in P:
            i = P["identification"]
            L += [f"Identification: intra-HD {fmt(i['intra_mean'])} ± {fmt(i['intra_sd'])} %, inter-HD "
                  f"{fmt(i['inter_mean'])} ± {fmt(i['inter_sd'])} %; threshold {fmt(i['threshold_pct'])} % gives an "
                  f"equal error rate of {sci(i['eer'])} (normal fits, an extrapolation; separation {fmt(i['gap_sd'], 1)} sd).", ""]
        L += ["**Ring-oscillator statistics**", "",
              "| Board | Mean RO freq. (MHz) | Spread (% sd) | Repeat noise (counts sd) | Median pair difference | Threshold (counts) | Temp. coeff. (%/C) |",
              "|---|---|---|---|---|---|---|"]
        for b, f in P["frequency"].items():
            L.append(f"| {b} | {fmt(f['f_mean_mhz'], 1)} | {fmt(f['spread_pct'])} | {fmt(f['noise_counts'])} | "
                     f"{fmt(f['diff_median_counts'], 0)} | {fmt(f['threshold_counts'], 0)} | {fmt(f['tempco_pct_per_c'], 3)} |")
        L += ["", f"Response autocorrelation, lags 1-8: {', '.join(fmt(x, 3) for x in P['response_autocorr_lag1_8'])} "
              f"(95 % noise band ± {fmt(P['autocorr_bound'], 3)}).", ""]
    B = R.get("boot")
    if B:
        L += ["## 2. Key regeneration at power-up (BOOT)", "",
              f"{B['successes']} of {B['trials']} boots succeeded (boards {', '.join(B['boards'])}). "
              f"Failure rate {B['failure_rate']:.2e}, exact 95 % interval {B['failure_ci95'][0]:.2e} - {B['failure_ci95'][1]:.2e}.",
              (f"Bits corrected per boot: mean {fmt(B['corrected_blocks_mean'])}, max {B['corrected_blocks_max']} (code limit: 18 of 255); " if R.get("code_nb", 0xB1) == 0xB1 else
               f"Corrected blocks per boot: mean {fmt(B['corrected_blocks_mean'])}, max {B['corrected_blocks_max']} (code limit: 1 error per block); ") +
              f"histogram {B['corrected_hist']}." + (f" Die temperature {fmt(B['temp_range'][0], 1)}-{fmt(B['temp_range'][1], 1)} C." if B['temp_range'] else ""), ""]
    T = R.get("trng")
    if T and (T["raw"] or T["restart"] or T["conditioned"]):
        L += ["## 3. True random number generator", ""]
        if T["raw"]:
            L += ["| Raw file | Samples | Ones (95 % CI) | max abs autocorr. (band) | P(1 after 0) / P(1 after 1) | H_MCV | H_Markov | zlib ratio |",
                  "|---|---|---|---|---|---|---|---|"]
            for r in T["raw"]:
                L.append(f"| {r['file']} | {r['samples']} | {100 * r['ones']:.2f} % ({100 * r['ones_ci95'][0]:.2f}-{100 * r['ones_ci95'][1]:.2f}) "
                         f"| {r['autocorr_max_abs']:.4f} ({r['autocorr_bound']:.4f}) | {r['p_1_after_0']:.3f} / {r['p_1_after_1']:.3f} "
                         f"| {r['h_mcv']:.3f} | {r['h_markov']:.3f} | {r['zlib_ratio']:.3f} |")
            L += ["", "H_MCV and H_Markov are Python versions of two SP 800-90B estimators (bits per sample). "
                  "The design's health tests assume 0.5 bit/sample; the official value is the minimum over all "
                  "estimators of NIST's `ea_non_iid` tool (commands below).", ""]
        for r in T["restart"]:
            L.append(f"Restart test ({r['rows']} restarts x {r['cols']} samples, H_I = {r['h_initial']:.3f}): "
                     f"largest row count {r['row_max']}, column count {r['col_max']}, cutoff {r['cutoff']} -> "
                     f"{'PASS' if r['passed'] else 'FAIL'}; row/column MCV {r['row_mcv']:.3f} / {r['col_mcv']:.3f}.")
        if T["restart"]:
            L.append("")
        C = T["conditioned"]
        if C:
            L += [f"Conditioned output (Ascon-Hash256), {C['sequences']} sequences of 1 Mbit, SP 800-22 subset:", "",
                  "| Test | Pass proportion | Minimum acceptable | Result | p-value uniformity |", "|---|---|---|---|---|"]
            for k, v in C["tests"].items():
                L.append(f"| {k} | {v['pass_proportion']:.3f} | {v['min_ok']:.3f} | {'PASS' if v['ok'] else 'FAIL'} | "
                         f"{fmt(v['pvalue_uniformity'], 4) if v['pvalue_uniformity'] is not None else 'needs 55+ sequences'} |")
            L.append("")
    S = R.get("sensor")
    if S:
        L += ["## 4. Tamper sensor", ""]
        if "idle" in S:
            i = S["idle"]
            L.append(f"Idle run: {fmt(i['hours'], 2)} h, {i['false_alarms']} false alarm(s); rate upper bound (95 %) "
                     f"{fmt(i['upper95_per_hour'], 3)} per hour" +
                     (f"; die temperature {fmt(i['temp_range'][0], 1)}-{fmt(i['temp_range'][1], 1)} C." if i["temp_range"] else "."))
            L.append("")
        if "clock_steps" in S:
            L += ["| PL clock (MHz) | Step | Trials | Detected | Rate (95 % CI) | Key wiped |", "|---|---|---|---|---|---|"]
            for f, v in S["clock_steps"].items():
                L.append(f"| {f} | {v['step_pct']:+.1f} % | {v['trials']} | {v['detected']} | {v['rate']:.2f} "
                         f"({v['ci95'][0]:.2f}-{v['ci95'][1]:.2f}) | {v['key_wiped']} |")
            L += ["", "Alarm threshold of the design: change > baseline >> 5 = 3.1 %. The PS clock can only be "
                  "set to 1000 MHz / integer, so the smallest step available on the board is about 9 %.", ""]
    Ti = R.get("timing")
    if Ti:
        L += ["## 5. Latency (100 MHz)", "", "| Command | Runs | Cycles (median) | Time (us) | Python call incl. overhead (us) |",
              "|---|---|---|---|---|"]
        for k, v in Ti.items():
            L.append(f"| {k} | {v['n']} | {v['cycles_median']:.0f} | {v['us_median']:.1f} | {fmt(v['wall_us_median'], 0)} |")
        L.append("")
    V = R.get("vivado")
    if V:
        L += ["## 6. FPGA implementation (Vivado reports)", ""]
        for k in ("lut", "ff", "bram", "slices", "dsp"):
            if k in V:
                L.append(f"- {k.upper()}: {V[k]['used']:.0f} of {V[k]['available']:.0f} ({V[k]['pct']:.1f} %)")
        if "power_w" in V:
            L.append(f"- On-chip power: {V['power_w']:.3f} W (dynamic {fmt(V.get('dynamic_w'), 3)} W, includes the Zynq PS)")
        if "wns_ns" in V:
            L.append(f"- Worst negative slack: {V['wns_ns']:.3f} ns")
        L.append("")
    if figs:
        L += ["## Figures", ""]
        for f, cap in figs:
            L += [f"![{cap}]({f})", "", f"*{cap}*", ""]
    L += ["## Official NIST tools (run on a PC)", "",
          "```",
          "# SP 800-90B entropy assessment (github.com/usnistgov/SP800-90B_EntropyAssessment, cpp/)",
          "./ea_non_iid -v trng_raw_board1_<t>_0.bin 1        # 1 bit per sample, 1,048,576 samples",
          "./ea_restart -v trng_restart_board1_<t>.bin 1 <H_I>  # H_I = result of ea_non_iid",
          "# SP 800-22 statistical test suite (sts-2.1.2) on the conditioned output, 100 x 1 Mbit",
          "./assess 1000000   # input file rand_board1_<t>.bin, binary format, 100 bitstreams",
          "```", ""]
    open(os.path.join(out, "report.md"), "w").write("\n".join(L))


# ===================================================================== self-test
def selftest():
    rng = np.random.default_rng(1)
    ok = True

    def chk(c, what):
        nonlocal ok
        print(("  PASS  " if c else "  FAIL  ") + what)
        ok &= c
    u = rng.integers(0, 2, 1_000_000, dtype=np.uint8)
    b = (rng.random(1_000_000) < 0.6).astype(np.uint8)
    chk(abs(mcv_entropy(u) - 1.0) < 0.01, f"MCV on ideal bits ~ 1.0 ({mcv_entropy(u):.4f})")
    chk(abs(mcv_entropy(b) - (-math.log2(0.6))) < 0.01, f"MCV on p=0.6 bits ~ 0.737 ({mcv_entropy(b):.4f})")
    chk(markov_entropy(u) > 0.98, f"Markov on ideal bits ~ 1.0 ({markov_entropy(u):.4f})")
    # sticky Markov chain: P(same) = 0.8 -> entropy rate -log2(0.8) = 0.32
    st = np.empty(1_000_000, np.uint8); st[0] = 0
    flips = rng.random(1_000_000) < 0.2
    st[1:] = np.cumsum(flips[1:]) % 2
    chk(abs(markov_entropy(st) + math.log2(0.8)) < 0.02, f"Markov on sticky chain ~ 0.32 ({markov_entropy(st):.4f})")
    chk(mcv_entropy(st) > 0.95, "MCV alone misses the correlation (why several estimators are needed)")
    p = sts_tests(u)
    chk(all(v > 0.001 for v in p.values()), "SP 800-22 subset: ideal bits pass " + str({k: round(v, 3) for k, v in p.items()}))
    p = sts_tests(b)
    chk(p["frequency"] < 1e-6 and p["runs"] < 1e-6, "SP 800-22 subset: biased bits fail frequency and runs")
    p = sts_tests(st)
    chk(p["runs"] < 1e-6 and p["approx_entropy"] < 1e-6, "SP 800-22 subset: correlated bits fail runs / approx. entropy")
    # NIST SP 800-22 example 2.1.8: epsilon = first 100 bits of e -> frequency p = 0.109599
    e100 = "1100100100001111110110101010001000100001011010001100001000110100110001001100011001100010100010111000"
    x = np.array([int(c) for c in e100])
    chk(abs(math.erfc(abs((2 * x - 1).sum()) / math.sqrt(100) / math.sqrt(2)) - 0.109599) < 1e-5,
        "frequency test reproduces the SP 800-22 worked example (0.109599)")
    chk(abs(runs_test(x) - 0.500798) < 1e-5, f"runs test reproduces the SP 800-22 example (0.500798: {runs_test(x):.6f})")
    chk(abs(cusum_test(x) - 0.219194) < 1e-5, f"cusum test reproduces the SP 800-22 example (0.219194: {cusum_test(x):.6f})")
    r = restart_sanity(rng.integers(0, 2, (1000, 1000), dtype=np.uint8), 0.9)
    chk(r["passed"], f"restart sanity passes on ideal data (max {r['row_max']}/{r['col_max']} < {r['cutoff']})")
    lo, hi = clopper_pearson(0, 1000)
    chk(abs(hi - 0.003682) < 2e-4, f"Clopper-Pearson 0/1000 upper bound ~ 0.0037 ({hi:.5f})")
    print("SELFTEST:", "PASS" if ok else "FAIL")
    return ok


# ===================================================================== main
def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("dirs", nargs="*", help="campaign_data folder(s)")
    ap.add_argument("-o", "--out", default="report")
    ap.add_argument("--sim-csv", help="use sim/puf_char.csv (simulation) as PUF data")
    ap.add_argument("--keep", type=float, default=0.44)
    ap.add_argument("--nb", type=lambda x: int(x, 0), default=0xB1,
                    help="code: 0xB1 = BCH(255,131) (default); 14 = Hamming(15,11) x 14 (older bitstreams)")
    ap.add_argument("--fclk", type=float, default=100.0, help="PL clock in MHz")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()
    if a.selftest:
        sys.exit(0 if selftest() else 1)
    os.makedirs(a.out, exist_ok=True)
    D = load_campaign(a.dirs)
    if a.sim_csv:
        D["puf"] = load_sim_csv(a.sim_csv)
    every = D["puf"] + D["boot"] + D["sensor_idle"] + D["sensor_clock"] + D["timing"] + D["trng_meta"]
    mock = any(r.get("mock") == "1" for r in every)
    if a.sim_csv:
        note = ("> **Source: SIMULATION** (behavioural RO model calibrated to published RO-PUF data, "
                "tb_puf_stats.v). These are model numbers, not silicon or FPGA measurements.")
    elif mock:
        note = "> **Source: MOCK DATA** (software stand-in, pipeline check only). These numbers mean nothing."
    else:
        note = f"> Source: board measurements from {', '.join(a.dirs)}."
    R, figs = {"code_nb": a.nb}, []
    puf_analysis(D["puf"], a.keep, a.nb, a.fclk, R, figs, a.out)
    boot_analysis(D["boot"], R, figs, a.out)
    trng_analysis(D, R, figs, a.out)
    sensor_analysis(D, R)
    timing_analysis(D, R, a.fclk)
    vivado_analysis(D, R)
    R["source"] = note
    write_report(R, figs, a.out, note)
    json.dump(R, open(os.path.join(a.out, "summary.json"), "w"), indent=1, default=float)
    print(open(os.path.join(a.out, "report.md")).read())


if __name__ == "__main__":
    main()
