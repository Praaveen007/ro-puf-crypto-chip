#!/usr/bin/env python3
"""
uniq_boards.py - is the PUF unique across boards, or set by the layout?

Compares the raw PUF counts of two or more boards that run the SAME bitstream
(puf_campaign.py ... puf --cond ref). For every pair p it uses the relative gap
    g_p = (cntA - cntB) / mean(cntA, cntB),  averaged over the repetitions.

Prints, for every pair of boards:
  - correlation of the gaps        (0 = silicon only, 1 = layout only)
  - shared / board-specific spread (common part (g1+g2)/2 vs (g1-g2)/2)
  - inter-board Hamming distance over all pairs (ideal 50 %)
  - with helper files: how many of each board's 210 key bits the other board
    reproduces at the same pairs (a clone succeeds if <= 1 error per block)
and writes a scatter/histogram figure.

usage:
  python3 scripts/uniq_boards.py board1/puf_raw.csv[.gz] board2/puf_raw.csv[.gz] \
      [--helpers board1/helper_board1.json board2/helper_board2.json] [-o fig.png]
"""
import argparse, csv, gzip, json
import numpy as np


def load(path, cond="ref"):
    op = gzip.open if path.endswith(".gz") else open
    d = {}
    with op(path, "rt") as fh:
        for r in csv.DictReader(fh):
            if r["cond"] != cond:
                continue
            d.setdefault(int(r["rep"]), {})[int(r["pair"])] = (int(r["cntA"]), int(r["cntB"]))
    reps = sorted(d)
    npairs = len(d[reps[0]])
    a = np.array([[d[k][p][0] for p in range(npairs)] for k in reps], float)
    b = np.array([[d[k][p][1] for p in range(npairs)] for k in reps], float)
    return a, b


def key_pairs(helper_path, npairs, nbits=210):
    h = json.load(open(helper_path))
    w = h["helper"]
    mask = np.array([(w[1 + p // 32] >> (p % 32)) & 1 for p in range(npairs)], bool)
    return np.flatnonzero(mask)[:nbits], h.get("id", "?")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("csv", nargs="+")
    ap.add_argument("--helpers", nargs="*", default=None)
    ap.add_argument("--cond", default="ref")
    ap.add_argument("-o", "--out", default="fig_uniqueness.png")
    a = ap.parse_args()

    gaps, bits = [], []
    for path in a.csv:
        ca, cb = load(path, a.cond)
        g = ((ca - cb) / ((ca + cb) / 2)).mean(0)
        gaps.append(g); bits.append(g > 0)
        print(f"{path}: {ca.shape[0]} reps, {ca.shape[1]} pairs, ones {np.mean(g > 0):.3f}, "
              f"gap spread {100 * g.std():.2f} %")
    keys = None
    if a.helpers:
        keys = [key_pairs(h, len(gaps[0])) for h in a.helpers]

    n = len(gaps)
    for i in range(n):
        for j in range(i + 1, n):
            g1, g2 = gaps[i], gaps[j]
            c, d = (g1 + g2) / 2, (g1 - g2) / 2
            print(f"\nboard {i + 1} vs board {j + 1}")
            print(f"  gap correlation          {np.corrcoef(g1, g2)[0, 1]:.3f}   (0 = silicon only)")
            print(f"  shared / specific spread {100 * c.std():.2f} % / {100 * d.std():.2f} %")
            print(f"  inter-board HD, all      {np.mean(bits[i] != bits[j]):.3f}   (ideal 0.5)")
            if keys:
                for src, dst in ((i, j), (j, i)):
                    kp, kid = keys[src]
                    diff = bits[src][kp] != bits[dst][kp]
                    blocks = diff.reshape(-1, 15).sum(1)
                    clone = bool(np.all(blocks <= 1))
                    print(f"  board {dst + 1} at board {src + 1}'s key pairs: {diff.sum()} of {len(kp)} bits differ, "
                          f"max {blocks.max()} per block -> clone {'ACCEPTED' if clone else 'refused'} (predicted)")

    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        g1, g2 = 100 * gaps[0], 100 * gaps[1]
        fig, ax = plt.subplots(1, 2, figsize=(11, 4.6), dpi=150)
        ax[0].scatter(g1, g2, s=8, c="#9aa5b1", label="all pairs")
        if keys:
            kp = keys[1][0]
            ax[0].scatter(g1[kp], g2[kp], s=10, c="#1f6fd1", label="board 2 key pairs")
        lim = max(abs(g1).max(), abs(g2).max()) * 1.05
        ax[0].plot([-lim, lim], [-lim, lim], "k--", lw=0.8)
        ax[0].set_xlim(-lim, lim); ax[0].set_ylim(-lim, lim)
        ax[0].set_xlabel("board 1 gap, %"); ax[0].set_ylabel("board 2 gap, %")
        ax[0].set_title(f"correlation {np.corrcoef(g1, g2)[0, 1]:.2f}", fontsize=10)
        ax[0].legend(fontsize=8)
        bins = np.linspace(-lim, lim, 121)                      # same bins for both parts
        ax[1].hist((g1 + g2) / 2, bins=bins, alpha=0.7, color="#9aa5b1",
                   label=f"shared (g1 + g2) / 2, sd {np.std((g1 + g2) / 2):.2f} %")
        ax[1].hist((g1 - g2) / 2, bins=bins, alpha=0.8, color="#e07b39",
                   label=f"board-specific (g1 - g2) / 2, sd {np.std((g1 - g2) / 2):.2f} %")
        ax[1].set_xlabel("gap component, %"); ax[1].set_ylabel("pairs"); ax[1].legend(fontsize=8)
        fig.tight_layout(); fig.savefig(a.out)
        print(f"\nfigure: {a.out}")
    except ImportError:
        pass


if __name__ == "__main__":
    main()
