"""
health_cutoffs.py - cutoff values for the TRNG health tests (NIST SP 800-90B
section 4.4) for a binary noise source.

  RCT : C = 1 + ceil(-log2(alpha) / H)
  APT : C = 1 + CRITBINOM(W, 2^-H, 1 - alpha)   (W = 1024 for binary sources)

usage: python3 health_cutoffs.py [H] [alpha_exp]      (defaults: H = 0.5, alpha = 2^-20)
The H value is an ASSUMPTION until you measure the raw entropy on hardware
(TRNG_RAW command + NIST SP 800-90B entropy assessment tool); then re-run this
script and set RCT_C / APT_C in rtl/ro_trng.v accordingly.
"""
import math
import sys


def binom_cdf(k, n, p):
    """P[X <= k] for X ~ Binomial(n, p), summed in log space for stability."""
    total = 0.0
    lp, lq = math.log(p), math.log1p(-p)
    for i in range(0, k + 1):
        total += math.exp(math.lgamma(n + 1) - math.lgamma(i + 1) - math.lgamma(n - i + 1)
                          + i * lp + (n - i) * lq)
    return total


def critbinom(n, p, conf):
    """Smallest k with P[X <= k] >= conf."""
    for k in range(n + 1):
        if binom_cdf(k, n, p) >= conf:
            return k
    return n


def main():
    H = float(sys.argv[1]) if len(sys.argv) > 1 else 0.5
    a_exp = int(sys.argv[2]) if len(sys.argv) > 2 else 20
    alpha = 2.0 ** -a_exp
    rct = 1 + math.ceil(a_exp / H)
    W = 1024
    apt = 1 + critbinom(W, 2.0 ** -H, 1 - alpha)
    print(f"H = {H} bit/sample, alpha = 2^-{a_exp}")
    print(f"RCT_C = {rct}")
    print(f"APT_W = {W}, APT_C = {apt}")


if __name__ == "__main__":
    main()
