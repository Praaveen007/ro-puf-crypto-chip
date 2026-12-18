import random, sys, bch255 as B
QUICK = len(sys.argv) > 1 and sys.argv[1] == 'quick'
random.seed(7)
rows=[]
cases=[]
for ne in range(0,19): cases += [ne]*(4 if QUICK else 60)   # correctable
for ne in range(19,41): cases += [ne]*(1 if QUICK else 20)   # beyond t
cases += [0]*(2 if QUICK else 20)
for ne in cases:
    d=random.getrandbits(B.K); c=B.encode(d); r=c
    for p in random.sample(range(B.N),ne): r ^= 1<<p
    dd,n,ok=B.decode(r)
    rows.append(f"{d:033x} {c:064x} {r:064x} {dd:033x} {int(ok)} {n if ok else 0:02x} {ne:02x}")
# burst / edge cases: errors at the ends
for pos in ([0],[254],[0,254],list(range(0,18)),list(range(237,255)),list(range(124,142))):
    d=random.getrandbits(B.K); c=B.encode(d); r=c
    for p in pos: r^=1<<p
    dd,n,ok=B.decode(r)
    rows.append(f"{d:033x} {c:064x} {r:064x} {dd:033x} {int(ok)} {n if ok else 0:02x} {len(pos):02x}")
open('build/bch255_vec.txt','w').write("\n".join(rows)+"\n")
print(len(rows),"vectors")
