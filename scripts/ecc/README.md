# BCH(255,131), t = 18 — error correction for the fuzzy extractor

Replaces Hamming(15,11) x 14 (corrects 1 bit per 15) with one BCH(255,131) block
that corrects any 18 bit errors in 255.

| Code | PUF bits | Secret bits | Highest bit-error rate for 1-in-a-million BOOT failure |
|---|---|---|---|
| Hamming(15,11) x 14 | 210 | 154 | below 0.01% (13% of boots fail at 1% bit errors) |
| BCH(255,131), t = 18 | 255 | 131 | about 2% |

Files
- `bch255.py` — Python reference (generator polynomial, encoder, inversionless
  Berlekamp-Massey, Chien search). `python3 bch255.py` runs a self-test.
- `gen_vec.py` — writes `build/bch255_vec.txt` (1,606 vectors: 0-18 errors must be
  corrected, 19-40 errors must be flagged, plus edge positions).
- `../../rtl/bch255.v` — bit-serial encoder (131 cycles) and decoder (about 1,230-1,560 cycles).
- `../../tb/tb_bch255.v` — checks the RTL against the vectors.

Run (from the repo root):

    mkdir -p build && python3 scripts/ecc/gen_vec.py
    iverilog -g2005 -o build/tb_bch255 tb/tb_bch255.v rtl/bch255.v && vvp -n build/tb_bch255

Result: 1,606 / 1,606 vectors match the reference; 1,166 / 1,166 patterns with up to
18 errors corrected; 440 / 440 patterns with 19-40 errors flagged uncorrectable.
IHP SG13G2 cell area (typical library): decoder 143,039 um^2, encoder 28,989 um^2.
