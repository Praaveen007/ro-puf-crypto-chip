"""
check_transcript.py - verify sim/transcript.txt (written by tb_puf_system.v)
against the specification, using the independent Python Ascon reference.

Checked per line type:
  ENROLL : s = Ascon-Hash256(TRNG words)[0:154 bits]
           W = r XOR Enc(s); ID|K_dbg = H(0x02||s); K_auth|K_data = H(0x01||s||mask||W)
  BOOT   : s = Dec(r' XOR W) and the same key derivation
  Enc/Dec: BCH(255,131) t=18 (ECC=1, scripts/ecc/bch255.py) or Hamming(15,11) x NB (ECC=0)
  AUTH   : response = Ascon-AEAD128(K_auth, nonce=challenge, AD='A', PT='') tag
  SESSION: K_sess   = Ascon-AEAD128(K_auth, nonce, AD='S', PT='') tag
  ENC    : ciphertext||tag = Ascon-AEAD128(key, nonce, AD, PT)
  HASH   : digest = Ascon-Hash256(msg)
  RAND   : result = Ascon-Hash256(raw TRNG words)    (conditioning)
  DBG    : token  = Ascon-AEAD128(K_dbg, nonce, AD='D', PT='') tag

usage: python3 check_transcript.py sim/transcript.txt
"""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "pynq"))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "ecc"))
import ascon_ref as ref  # noqa: E402
import bch255  # noqa: E402

N_RO, NB, ECC = 1024, 14, 0  # overwritten by the transcript's PARAMS line


def set_params(n_ro, nb, ecc=0):
    global N_RO, NB, ECC, CODE, P, RAW, SEC, MW, OW, HW, NW1, NW2
    N_RO, NB, ECC = n_ro, nb, ecc
    P = N_RO // 2
    if ECC:
        RAW, SEC, CODE = bch255.N, bch255.K, 0xB1
    else:
        RAW, SEC, CODE = 15 * NB, 11 * NB, NB
    MW, OW = (P + 31) // 32, (RAW + 31) // 32
    HW = 1 + MW + OW + 4
    NW1 = (8 + SEC + P + RAW + 63) // 64
    NW2 = (8 + SEC + 63) // 64


set_params(N_RO, NB)

DATA_POS = [3, 5, 6, 7, 9, 10, 11, 12, 13, 14, 15]


def ham_enc(d11):
    c = [0] * 16                       # 1-indexed positions
    for k, pos in enumerate(DATA_POS):
        c[pos] = (d11 >> k) & 1
    for p in (1, 2, 4, 8):
        c[p] = 0
        for pos in range(1, 16):
            if pos != p and (pos & p):
                c[p] ^= c[pos]
    return sum(c[pos] << (pos - 1) for pos in range(1, 16))


def ham_dec(c15):
    c = [0] + [(c15 >> (p - 1)) & 1 for p in range(1, 16)]
    s = 0
    for pos in range(1, 16):
        if c[pos]:
            s ^= pos
    if s:
        c[s] ^= 1
    return sum(c[pos] << k for k, pos in enumerate(DATA_POS)), int(s != 0)


def enc_s(s):
    if ECC:
        return bch255.encode(s)
    return sum(ham_enc((s >> (11 * b)) & 0x7FF) << (15 * b) for b in range(NB))


def dec_c(c):
    if ECC:
        d, n, ok = bch255.decode(c)
        return (d if ok else None), n
    s, n = 0, 0
    for b in range(NB):
        d, k = ham_dec((c >> (15 * b)) & 0x7FFF)
        s |= d << (11 * b)
        n += k
    return s, n


def le(x, nbytes):
    return x.to_bytes(nbytes, "little")


def tag_of(key, nonce, dom):
    return int.from_bytes(ref.aead_encrypt(le(key, 16), le(nonce, 16), bytes([dom]), b"")[-16:], "little")


def derive(s, mask, w):
    v2 = 0x02 | (s << 8)
    h2 = int.from_bytes(ref.hash256(le(v2, NW2 * 8)), "little")
    v1 = 0x01 | (s << 8) | (mask << (8 + SEC)) | (w << (8 + SEC + P))
    h1 = int.from_bytes(ref.hash256(le(v1, NW1 * 8)), "little")
    M = (1 << 128) - 1
    return dict(id=h2 & M, kdbg=h2 >> 128, kauth=h1 & M, kdata=h1 >> 128)


def parse_helper(hexstr):
    v = int(hexstr, 16)
    words = [(v >> (32 * i)) & 0xFFFFFFFF for i in range(HW)]
    mask = sum(words[1 + i] << (32 * i) for i in range(MW)) & ((1 << P) - 1)
    w = sum(words[1 + MW + i] << (32 * i) for i in range(OW)) & ((1 << RAW) - 1)
    idref = sum(words[1 + MW + OW + i] << (32 * i) for i in range(4))
    return words[0], mask, w, idref


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else "sim/transcript.txt"
    n_ok = n_bad = 0
    counts = {}

    def chk(cond, what):
        nonlocal n_ok, n_bad
        if cond:
            n_ok += 1
        else:
            n_bad += 1
            print("MISMATCH:", what)

    for line in open(path):
        parts = line.split()
        if not parts:
            continue
        kind = parts[0]
        kv = dict(p.split("=", 1) for p in parts[1:])
        counts[kind] = counts.get(kind, 0) + 1
        if kind == "PARAMS":
            set_params(int(kv["N_RO"]), int(kv["NB"]), int(kv.get("ECC", "0")))
            continue
        H = lambda k: int(kv[k], 16)  # noqa: E731
        B = lambda k: bytes.fromhex(kv.get(k, ""))  # noqa: E731
        if kind in ("ENROLL", "BOOT"):
            hdr, mask, w, idref = parse_helper(kv["helper"])
            s, r = H("s"), H("rsel")
            chk(hdr & 0xFF == 1 and (hdr >> 8) & 0xFF == CODE, f"{kind} header")
            if kind == "ENROLL":
                if "words" in kv:
                    words = H("words")
                    s_exp = int.from_bytes(ref.hash256(le(words, 128)), "little") & ((1 << SEC) - 1)
                    chk(s == s_exp, "ENROLL s = Hash(TRNG words)")
                chk(w == r ^ enc_s(s), "ENROLL W = r xor Enc(s)")
                chk(bin(mask).count("1") >= RAW, "ENROLL mask has enough stable pairs")
            else:
                s_dec, _ = dec_c(r ^ w)
                chk(s == s_dec, "BOOT s = Dec(r' xor W)")
            d = derive(s, mask, w)
            chk(d["id"] == H("id") and idref == H("id"), f"{kind} ID")
            if "kdbg" in kv:
                chk(d["kdbg"] == H("kdbg"), f"{kind} K_dbg")
            chk(d["kauth"] == H("kauth"), f"{kind} K_auth")
            chk(d["kdata"] == H("kdata"), f"{kind} K_data")
        elif kind == "AUTH":
            chk(tag_of(H("key"), H("nonce"), 0x41) == H("tag"), "AUTH response")
        elif kind == "SESSION":
            chk(tag_of(H("key"), H("nonce"), 0x53) == H("ksess"), "SESSION key")
        elif kind == "ENC":
            out = ref.aead_encrypt(le(H("key"), 16), le(H("nonce"), 16), B("ad"), B("pt"))
            chk(out[:-16] == B("ct"), "ENC ciphertext")
            chk(int.from_bytes(out[-16:], "little") == H("tag"), "ENC tag")
        elif kind == "HASH":
            chk(int.from_bytes(ref.hash256(B("msg")), "little") == H("digest"), "HASH digest")
        elif kind == "RAND":
            chk(int.from_bytes(ref.hash256(le(H("words"), 128)), "little") == H("res"), "RAND conditioning")
        elif kind == "DBG":
            chk(tag_of(H("kdbg"), H("nonce"), 0x44) == H("token"), "DBG token")
    print("transcript records:", ", ".join(f"{k} x{v}" for k, v in sorted(counts.items())))
    print(f"spec checks: {n_ok} ok, {n_bad} mismatches")
    print("RESULT:", "PASS" if n_bad == 0 and n_ok > 0 else "FAIL")
    sys.exit(0 if n_bad == 0 and n_ok > 0 else 1)


if __name__ == "__main__":
    main()
