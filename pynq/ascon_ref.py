"""
ascon_ref.py - compact pure-Python reference model of NIST SP 800-232
Ascon-AEAD128 and Ascon-Hash256.

Used as the golden model for the Verilog testbenches and as the
software check inside the PYNQ driver. Byte order follows SP 800-232:
bytes are loaded into 64-bit lanes little-endian.

Verified against the official ascon-c KAT files
(LWC_AEAD_KAT_128_128.txt and LWC_HASH_KAT_128_256.txt) by
scripts/check_ref_kat.py.
"""

MASK64 = (1 << 64) - 1

# Round constants for the 12-round permutation; p8 uses the last 8.
RC = [((0xF - i) << 4) | i for i in range(12)]

IV_AEAD128 = 0x00001000808C0001
IV_HASH256 = 0x0000080100CC0002


def _rotr(x, r):
    return ((x >> r) | (x << (64 - r))) & MASK64


def permutation(S, rounds):
    """Apply the Ascon permutation p^rounds in place (rounds = 12 or 8)."""
    for i in range(12 - rounds, 12):
        S[2] ^= RC[i]
        # substitution layer (bitsliced 5-bit S-box)
        S[0] ^= S[4]; S[4] ^= S[3]; S[2] ^= S[1]
        T = [(~S[j] & MASK64) & S[(j + 1) % 5] for j in range(5)]
        for j in range(5):
            S[j] ^= T[(j + 1) % 5]
        S[1] ^= S[0]; S[0] ^= S[4]; S[3] ^= S[2]; S[2] = ~S[2] & MASK64
        # linear diffusion layer
        S[0] ^= _rotr(S[0], 19) ^ _rotr(S[0], 28)
        S[1] ^= _rotr(S[1], 61) ^ _rotr(S[1], 39)
        S[2] ^= _rotr(S[2], 1) ^ _rotr(S[2], 6)
        S[3] ^= _rotr(S[3], 10) ^ _rotr(S[3], 17)
        S[4] ^= _rotr(S[4], 7) ^ _rotr(S[4], 41)


def _b2i(b):
    return int.from_bytes(b, "little")


def _i2b(x, n=8):
    return (x & MASK64).to_bytes(8, "little")[:n]


def _pad(block, rate):
    """Pad a partial block (len < rate) with 0x01 then zeros."""
    return bytes(block) + b"\x01" + bytes(rate - len(block) - 1)


def _aead_init(key, nonce):
    K0, K1 = _b2i(key[0:8]), _b2i(key[8:16])
    S = [IV_AEAD128, K0, K1, _b2i(nonce[0:8]), _b2i(nonce[8:16])]
    permutation(S, 12)
    S[3] ^= K0
    S[4] ^= K1
    return S, K0, K1


def _aead_ad(S, ad):
    if len(ad) > 0:
        ad = bytes(ad)
        full = len(ad) - (len(ad) % 16)
        blocks = [ad[i:i + 16] for i in range(0, full, 16)]
        blocks.append(_pad(ad[full:], 16))
        for blk in blocks:
            S[0] ^= _b2i(blk[0:8])
            S[1] ^= _b2i(blk[8:16])
            permutation(S, 8)
    S[4] ^= 1 << 63  # domain separation


def _aead_final(S, K0, K1):
    S[2] ^= K0
    S[3] ^= K1
    permutation(S, 12)
    S[3] ^= K0
    S[4] ^= K1
    return _i2b(S[3]) + _i2b(S[4])


def aead_encrypt(key, nonce, ad, pt):
    """Return ciphertext || 16-byte tag."""
    assert len(key) == 16 and len(nonce) == 16
    S, K0, K1 = _aead_init(key, nonce)
    _aead_ad(S, ad)
    pt = bytes(pt)
    ct = b""
    full = len(pt) - (len(pt) % 16)
    for i in range(0, full, 16):
        S[0] ^= _b2i(pt[i:i + 8])
        S[1] ^= _b2i(pt[i + 8:i + 16])
        ct += _i2b(S[0]) + _i2b(S[1])
        permutation(S, 8)
    last = _pad(pt[full:], 16)
    S[0] ^= _b2i(last[0:8])
    S[1] ^= _b2i(last[8:16])
    ct += (_i2b(S[0]) + _i2b(S[1]))[:len(pt) - full]
    return ct + _aead_final(S, K0, K1)


def aead_decrypt(key, nonce, ad, ct_and_tag):
    """Return plaintext, or None if the tag does not verify."""
    pt, ok = aead_decrypt_unverified(key, nonce, ad, ct_and_tag)
    return pt if ok else None


def aead_decrypt_unverified(key, nonce, ad, ct_and_tag):
    """Return (plaintext, tag_ok). The plaintext is what a streaming
    decryptor releases before the tag check; callers must drop it if not tag_ok."""
    assert len(key) == 16 and len(nonce) == 16 and len(ct_and_tag) >= 16
    ct, tag = bytes(ct_and_tag[:-16]), bytes(ct_and_tag[-16:])
    S, K0, K1 = _aead_init(key, nonce)
    _aead_ad(S, ad)
    pt = b""
    full = len(ct) - (len(ct) % 16)
    for i in range(0, full, 16):
        c0, c1 = _b2i(ct[i:i + 8]), _b2i(ct[i + 8:i + 16])
        pt += _i2b(S[0] ^ c0) + _i2b(S[1] ^ c1)
        S[0], S[1] = c0, c1
        permutation(S, 8)
    r = len(ct) - full
    sbytes = bytearray(_i2b(S[0]) + _i2b(S[1]))
    for j in range(r):
        p = sbytes[j] ^ ct[full + j]
        pt += bytes([p])
        sbytes[j] = ct[full + j]
    sbytes[r] ^= 0x01
    S[0], S[1] = _b2i(sbytes[0:8]), _b2i(sbytes[8:16])
    calc = _aead_final(S, K0, K1)
    diff = 0
    for a, b in zip(calc, tag):
        diff |= a ^ b
    return pt, diff == 0


def hash256(msg):
    """Ascon-Hash256: 32-byte digest."""
    S = [IV_HASH256, 0, 0, 0, 0]
    permutation(S, 12)
    msg = bytes(msg)
    full = len(msg) - (len(msg) % 8)
    blocks = [msg[i:i + 8] for i in range(0, full, 8)]
    blocks.append(_pad(msg[full:], 8))
    for blk in blocks:
        S[0] ^= _b2i(blk)
        permutation(S, 12)
    H = b""
    for _ in range(4):
        H += _i2b(S[0])
        permutation(S, 12)
    return H


def hash256_initial_state():
    """State after IV + p12 for Ascon-Hash256 (constant; hard-wired in RTL)."""
    S = [IV_HASH256, 0, 0, 0, 0]
    permutation(S, 12)
    return S
