"""
puf_stats.py - standard PUF quality metrics from raw RO pair counts.

Input CSV (same format from simulation and from the board):
    chip,cond,pair,cntA,cntB
cond "ref" is the enrollment reference; every other condition is compared
with it. Bit = 1 if cntA > cntB.

Metrics (ideal values in brackets):
  uniformity     fraction of 1s per chip                          [50 %]
  uniqueness     mean pairwise Hamming distance between chips     [50 %]
  bit-aliasing   per pair, fraction of chips answering 1          [50 %]
  reliability    100 % - mean bit-flip rate vs "ref" per condition [100 %]
  stable pairs   fraction with |cntA-cntB| >= threshold, and how many of
                 those still flip (what the fuzzy extractor actually sees)

usage: python3 puf_stats.py puf_char.csv [keep_fraction]
  keep_fraction (default 0.44): per chip, keep the most stable pairs, like the
  factory calibration does (226 of 512 pairs = 0.44).
"""
import csv
import itertools
import statistics
import sys
from collections import defaultdict


def main():
    path = sys.argv[1]
    keep = float(sys.argv[2]) if len(sys.argv) > 2 else 0.44
    data = defaultdict(dict)                 # data[(chip, cond)][pair] = (a, b)
    for row in csv.DictReader(open(path)):
        data[(int(row["chip"]), row["cond"])][int(row["pair"])] = (int(row["cntA"]), int(row["cntB"]))
    chips = sorted({c for c, _ in data})
    conds = sorted({k for _, k in data}, key=lambda x: (x != "ref", x))
    pairs = sorted(data[(chips[0], "ref")])
    n = len(pairs)
    bits = {key: [int(v[p][0] > v[p][1]) for p in pairs] for key, v in data.items()}

    uni = [100.0 * sum(bits[(c, "ref")]) / n for c in chips]
    print(f"chips: {len(chips)}, pairs per chip: {n}, keep fraction for the key: {keep:.2f}")
    print(f"uniformity   : mean {statistics.mean(uni):5.1f} %   (min {min(uni):.1f}, max {max(uni):.1f})   ideal 50 %")
    if len(chips) > 1:
        hds = [100.0 * sum(x != y for x, y in zip(bits[(a, "ref")], bits[(b, "ref")])) / n
               for a, b in itertools.combinations(chips, 2)]
        print(f"uniqueness   : mean {statistics.mean(hds):5.1f} %   (min {min(hds):.1f}, max {max(hds):.1f})   ideal 50 %")
        alias = [100.0 * sum(bits[(c, 'ref')][i] for c in chips) / len(chips) for i in range(n)]
        print(f"bit-aliasing : mean {statistics.mean(alias):5.1f} %   (sd {statistics.pstdev(alias):.1f})   ideal 50 %")
    stab, thrs = {}, []
    for c in chips:
        d = [abs(data[(c, 'ref')][p][0] - data[(c, 'ref')][p][1]) for p in pairs]
        t = sorted(d, reverse=True)[max(0, int(keep * n) - 1)]
        thrs.append(t)
        stab[c] = [x >= t for x in d]
    print(f"threshold    : keeps the top {keep:.0%} of pairs -> {min(thrs)}..{max(thrs)} counts (per chip)")
    for cond in conds:
        if cond == "ref":
            continue
        fr_all, fr_st = [], []
        for c in chips:
            if (c, cond) not in bits:
                continue
            ref_b, b = bits[(c, "ref")], bits[(c, cond)]
            fr_all.append(100.0 * sum(x != y for x, y in zip(ref_b, b)) / n)
            st = [i for i in range(n) if stab[c][i]]
            fr_st.append(100.0 * sum(ref_b[i] != b[i] for i in st) / max(1, len(st)))
        if fr_all:
            print(f"reliability  : {cond:8s} all pairs {100 - statistics.mean(fr_all):6.2f} %"
                  f"   stable pairs only {100 - statistics.mean(fr_st):6.2f} %"
                  f"   (worst chip flips {max(fr_st):.2f} % of stable bits)")


if __name__ == "__main__":
    main()
