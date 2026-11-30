import random

M64 = 1 << 64
MASK = M64 - 1


def gen(d):
    """unsigned magic, LLVM BuildUDIV style.
    returns (s, m, add)  where m < 2^64 always, add = needs the 'add' step.
    """
    for s in range(1, 64):
        num = 1 << (64 + s)
        mf = -(-num // d)                 # ceil(2^(64+s)/d)
        e = mf * d - num
        if e >= (1 << s):
            continue
        if mf < M64:
            return s, mf, False
        # mf has 65 bits: m_low = mf - 2^64, and we use the add variant
        return s, mf - M64, True
    return None


def run(d, s, m, add, a):
    hi = (a * m) >> 64
    if add:
        q = (hi + ((a - hi) >> 1)) >> (s - 1)
    else:
        q = hi >> s
    return q


def check(d, s, m, add, trials=8000):
    A = [0, 1, 2, d - 1, d, d + 1, d + 2, 2**31 - 1, 2**31, 2**32 - 1, 2**32,
         2**40, 2**47, 2**48, 2**55, 2**62, 2**63 - 1, 2**63, 2**63 + 1,
         M64 - 1, M64 - 2, M64 - d, M64 - d + 1, 23860 * 104729, 2498833940,
         104729 * 40000, M64 // d, M64 // d + 1, (M64 // d) * d,
         (M64 // d) * d - 1]
    A += [random.randrange(0, M64) for _ in range(trials)]
    bad = []
    for a in A:
        if 0 <= a < M64:
            if run(d, s, m, add, a) != a // d:
                bad.append(a)
    return bad


if __name__ == "__main__":
    random.seed(99)
    ds = [3, 5, 6, 7, 9, 10, 12, 97, 99, 100, 128, 997, 1000, 1024, 4093,
          10007, 104729, 65537, 1000003, 123456789, 2654435761, 999999937,
          2147483647, 2**30 - 35, 987654321, 10**9 + 7]
    total = 0
    for d in ds:
        r = gen(d)
        if r is None:
            print("d=%-12d NO MAGIC -> idiv" % d)
            continue
        s, m, add = r
        bad = check(d, s, m, add, 6000)
        print("d=%-12d s=%-2d m=%-20d add=%d bad=%d" % (d, s, m, add, len(bad)))
        total += len(bad)
    for d in (7, 97, 997, 1000, 4093, 104729):
        s, m, add = gen(d)
        bad = sum(1 for a in range(0, 200000) if run(d, s, m, add, a) != a // d)
        print("EXH d=%-8d s=%-2d add=%d first200k_bad=%d" % (d, s, add, bad))
        total += bad
    print("TOTAL FAILS", total)
