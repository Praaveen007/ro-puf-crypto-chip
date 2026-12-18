"""Reference BCH(255,131) t=18 over GF(2^8), primitive poly x^8+x^4+x^3+x^2+1 (0x11D).
Codeword bit c[i] = coefficient of x^i. Systematic: c[123:0] parity, c[254:124] = data d[130:0]."""
N, K, T = 255, 131, 18
PRIM = 0x11D
EXP = [0]*512; LOG = [0]*256
x = 1
for i in range(255):
    EXP[i] = x; LOG[x] = i
    x <<= 1
    if x & 0x100: x ^= PRIM
for i in range(255, 512): EXP[i] = EXP[i-255]
def gmul(a, b):
    if a == 0 or b == 0: return 0
    return EXP[LOG[a] + LOG[b]]
def gpow(e): return EXP[e % 255]

def minpoly(e):
    # minimal polynomial of alpha^e over GF(2): product over conjugates
    conj = []; c = e % 255
    while c not in conj: conj.append(c); c = (c*2) % 255
    p = [1]                      # coefficients in GF(256), low order first
    for cc in conj:
        r = gpow(cc); q = [0]*(len(p)+1)
        for i, a in enumerate(p):
            q[i+1] ^= a; q[i] ^= gmul(a, r)
        p = q
    assert all(a in (0, 1) for a in p)
    return p, tuple(sorted(conj))

def polymul2(a, b):  # GF(2) polys as int bitmasks
    r = 0
    while b:
        if b & 1: r ^= a
        a <<= 1; b >>= 1
    return r
def tobits(p): return sum(c << i for i, c in enumerate(p))

seen = set(); G = 1
for e in range(1, 2*T+1):
    p, cs = minpoly(e)
    if cs in seen: continue
    seen.add(cs); G = polymul2(G, tobits(p))
NP = G.bit_length() - 1
assert NP == N - K, NP

def polymod2(a, m):
    dm = m.bit_length() - 1
    while a.bit_length() - 1 >= dm:
        a ^= m << (a.bit_length() - 1 - dm)
    return a

def encode(d):            # d: int with K bits -> codeword int with N bits
    assert d >> K == 0
    p = polymod2(d << NP, G)
    return (d << NP) | p

def encode_lfsr(d):       # bit-serial LFSR model of the Verilog encoder
    p = 0; g = G & ((1 << NP) - 1)
    for i in range(K-1, -1, -1):
        fb = ((d >> i) & 1) ^ ((p >> (NP-1)) & 1)
        p = (p << 1) & ((1 << NP) - 1)
        if fb: p ^= g
    return (d << NP) | p

def syndromes(r):
    S = [0]*(2*T+1)
    for j in range(1, 2*T+1):
        s = 0
        for i in range(N-1, -1, -1):          # Horner, MSB first (as in hardware)
            s = gmul(s, gpow(j)) ^ ((r >> i) & 1)
        S[j] = s
    return S

def ibm(S):               # inversionless Berlekamp-Massey
    lam = [1] + [0]*(2*T+1); B = [1] + [0]*(2*T+1); L = 0; gam = 1
    for r in range(1, 2*T+1):
        d = 0
        for j in range(0, L+1):
            if r - j >= 1: d ^= gmul(lam[j], S[r-j])
        Tn = [gmul(gam, lam[i]) ^ (gmul(d, B[i-1]) if i else 0) for i in range(len(lam))]
        if d != 0 and 2*L <= r-1:
            B = lam[:]; L = r - L; gam = d
        else:
            B = [0] + B[:-1]
        lam = Tn
    return lam[:T+1], L

def decode(r):
    S = syndromes(r)
    if all(s == 0 for s in S[1:]): return r >> NP, 0, True
    lam, L = ibm(S)
    if L > T: return r >> NP, L, False
    err = 0; n = 0
    for i in range(N):                       # Chien: root at alpha^-i -> error at i
        v = 0
        for j in range(T+1): v ^= gmul(lam[j], gpow(-i*j))
        if v == 0: err |= 1 << i; n += 1
    ok = (n == L)
    return ((r ^ err) >> NP) if ok else (r >> NP), n, ok

if __name__ == "__main__":
    import random
    random.seed(1)
    print("g(x) degree", NP, "hex", hex(G))
    for trial in range(300):
        d = random.getrandbits(K); c = encode(d); assert c == encode_lfsr(d)
        ne = random.randint(0, T)
        pos = random.sample(range(N), ne); r = c
        for p in pos: r ^= 1 << p
        dd, n, ok = decode(r); assert ok and dd == d and n == ne, (trial, ne, n, ok)
    bad = 0
    for trial in range(200):
        d = random.getrandbits(K); c = encode(d)
        ne = random.randint(T+1, 40); r = c
        for p in random.sample(range(N), ne): r ^= 1 << p
        dd, n, ok = decode(r)
        if ok and dd == d: bad += 1
    print("t<=18: 300/300 corrected;", "t>18: wrongly 'fixed' to the right data:", bad, "/200 (expected 0)")
