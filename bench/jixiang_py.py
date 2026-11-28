"""Equivalent workload to src/jixiang64.asm, for a like-for-like comparison.

Same row model (64B aligned, 8 x uint64 fields), same digest, same
"one version save every 8 rows" rule with an appended 32-byte journal
record, all arithmetic mod 2**64.

Three tiers are measured so the comparison is not a strawman:
  1. pure Python loop          - what the code looks like when written naively
  2. NumPy vectorised          - what a competent Python engineer would ship
  3. NumPy + 8 processes       - the Python answer to "use all cores"

Run:  python bench/jixiang_py.py [rows]
"""

import os
import sys
import time
import tempfile
import multiprocessing as mp

import numpy as np

MASK = (1 << 64) - 1
GOLDEN = 0x9E3779B97F4A7C15
GINV = 0xF1DE83E19937733D
K_MIX1 = 0x1F123BB5
K_MIX2 = 0x27220A95
SAVE_PERIOD = 8
F0, F1, F2, F3, VER = 0, 1, 2, 3, 4

np.seterr(over="ignore")


def init_rows(n):
    """rows[i] = [i, 3i+1, 5i+7, 7i+11, 0, 0, 0, 0] in uint64."""
    rows = np.zeros((n, 8), dtype=np.uint64)
    idx = np.arange(n, dtype=np.uint64)
    rows[:, F0] = idx
    rows[:, F1] = idx * np.uint64(3) + np.uint64(1)
    rows[:, F2] = idx * np.uint64(5) + np.uint64(7)
    rows[:, F3] = idx * np.uint64(7) + np.uint64(11)
    return rows


def digest_vec(idx, f1, f2, f3):
    """Vectorised version of the assembly inner-loop digest."""
    h = idx * np.uint64(GOLDEN)
    h = h ^ (f1 * np.uint64(K_MIX1))
    h = h + np.bitwise_or(f2 << np.uint64(29), f2 >> np.uint64(35))
    h = h ^ (f3 * np.uint64(K_MIX2))
    h = h ^ (h >> np.uint64(31))
    return h * np.uint64(GOLDEN)


def rotr(x, n):
    return ((x >> n) | (x << (64 - n))) & MASK


def digest_scalar(i, f1, f2, f3):
    h = (i * GOLDEN) & MASK
    h ^= (f1 * K_MIX1) & MASK
    h = (h + rotr(f2, 64 - 29)) & MASK
    h ^= (f3 * K_MIX2) & MASK
    h ^= h >> 31
    return (h * GOLDEN) & MASK


# ----------------------------------------------------------------------
# tier 1: pure Python
# ----------------------------------------------------------------------
def run_pure(n):
    rows = [[0] * 8 for _ in range(n)]
    for i in range(n):
        r = rows[i]
        r[0] = i
        r[1] = 3 * i + 1
        r[2] = 5 * i + 7
        r[3] = 7 * i + 11

    out = [0] * n
    journal = []
    t0 = time.perf_counter()
    acc_x = acc_a = 0
    for i in range(n):
        r = rows[i]
        h = digest_scalar(i, r[1], r[2], r[3])
        out[i] = h
        acc_x ^= h
        acc_a = (acc_a + h) & MASK
        if i % SAVE_PERIOD == 0:
            r[4] += 1
            r[0] = (r[0] + GOLDEN) & MASK
            journal.append((i, r[4], r[0], h))
    dt = time.perf_counter() - t0
    return dt, acc_x, acc_a, len(journal)


# ----------------------------------------------------------------------
# tier 2: NumPy, single thread
# ----------------------------------------------------------------------
def run_numpy(rows, start, count):
    sl = slice(start, start + count)
    view = rows[sl]
    n = count
    idx = np.arange(start, start + n, dtype=np.uint64)

    t0 = time.perf_counter()
    marks = digest_vec(idx, view[:, F1], view[:, F2], view[:, F3])

    # one save every SAVE_PERIOD rows, decided by absolute row index
    first = (-start) % SAVE_PERIOD
    save_idx = np.arange(first, n, SAVE_PERIOD, dtype=np.int64)
    view[save_idx, VER] += np.uint64(1)
    view[save_idx, F0] += np.uint64(GOLDEN)

    journal = np.empty((save_idx.size, 4), dtype=np.uint64)
    journal[:, 0] = idx[save_idx]
    journal[:, 1] = view[save_idx, VER]
    journal[:, 2] = view[save_idx, F0]
    journal[:, 3] = marks[save_idx]

    acc_x = int(np.bitwise_xor.reduce(marks))
    acc_a = int(marks.sum(dtype=np.uint64))
    dt = time.perf_counter() - t0
    return dt, acc_x, acc_a, save_idx.size


def _worker(args):
    path, start, count, total = args
    rows = np.memmap(path, dtype=np.uint64, mode="r+", shape=(total, 8))
    res = run_numpy(rows, start, count)
    rows.flush()
    return res


# ----------------------------------------------------------------------
# version-save latency, measured the same way as phase [4]
# ----------------------------------------------------------------------
def bench_save(rows, n):
    saves = n // SAVE_PERIOD
    t0 = time.perf_counter()
    view = rows[::SAVE_PERIOD]
    view[:, VER] += np.uint64(1)
    view[:, F0] += np.uint64(GOLDEN)
    dt = time.perf_counter() - t0
    return dt / saves * 1e9  # ns per save


# ----------------------------------------------------------------------
# checkpoint: 64-byte state, same shape as .jxstate
# ----------------------------------------------------------------------
def bench_checkpoint(next_row, xor_acc, add_acc, saves, rows_n):
    import struct

    blob = struct.pack("<Q8sQQQQQ", 0x31584154, b"\0" * 8, next_row, xor_acc,
                       add_acc, saves, rows_n)
    buf = bytearray(blob.ljust(64, b"\0"))

    fn = os.path.join(tempfile.gettempdir(), ".jxstate_py")
    t0 = time.perf_counter()
    with open(fn, "wb") as f:
        f.write(buf)
    save_ns = (time.perf_counter() - t0) * 1e9

    t0 = time.perf_counter()
    with open(fn, "rb") as f:
        data = f.read(64)
    load_ns = (time.perf_counter() - t0) * 1e9
    os.remove(fn)
    assert len(data) == 64
    return save_ns, load_ns


def mrows(dt, n):
    return n / dt / 1e6


def main():
    n = int(sys.argv[1]) if len(sys.argv) > 1 else 1 << 20
    print(f"Python {sys.version.split()[0]} / numpy {np.__version__}")
    print(f"rows = {n:,}, working set = {n * 64 / 2**20:.0f} MB\n")

    # ---- tier 1: pure Python (scaled down, it is far too slow at 1M) ----
    n_small = min(n, 50_000)
    dt, x, a, saves = run_pure(n_small)
    print(f"[1] pure Python loop      {mrows(dt, n_small):9.2f} Mrows/s "
          f"({n_small:,} rows in {dt * 1e3:.1f} ms)")

    # ---- tier 2: NumPy single thread ----
    rows = init_rows(n)
    run_numpy(rows, 0, n)                       # warm up
    rows = init_rows(n)
    dt_np, x_np, a_np, saves_np = run_numpy(rows, 0, n)
    print(f"[2] NumPy single thread   {mrows(dt_np, n):9.2f} Mrows/s "
          f"({dt_np * 1e3:.1f} ms, {saves_np:,} saves)")

    # ---- tier 3: NumPy + 8 processes ----
    nproc = min(8, os.cpu_count() or 1)
    path = os.path.join(tempfile.gettempdir(), ".jx_rows_py.dat")
    big = np.memmap(path, dtype=np.uint64, mode="w+", shape=(n, 8))
    big[:] = init_rows(n)
    big.flush()

    per = n // nproc
    jobs = [(path, i * per, per if i < nproc - 1 else n - i * per, n)
            for i in range(nproc)]

    # warm the pool first so process start-up is not billed to the scan,
    # and report the best of several dispatches
    with mp.Pool(nproc) as pool:
        pool.map(_worker, jobs)                 # warm-up
        best = min(
            (lambda: (lambda t0: (pool.map(_worker, jobs),
                                  time.perf_counter() - t0)[1])(
                time.perf_counter()))()
            for _ in range(3)
        )
    dt_mp = best
    print(f"[3] NumPy + {nproc} processes   {mrows(dt_mp, n):9.2f} Mrows/s "
          f"({dt_mp * 1e3:.1f} ms)")

    del big
    os.remove(path)

    # ---- latency metrics ----
    rows = init_rows(n)
    save_ns = bench_save(rows, n)
    ck_save, ck_load = bench_checkpoint(n // 2, x_np, a_np, saves_np, n)

    print(f"\n  version save          {save_ns:9.1f} ns")
    print(f"  checkpoint write      {ck_save:9.0f} ns")
    print(f"  checkpoint read       {ck_load:9.0f} ns")


if __name__ == "__main__":
    mp.freeze_support()
    main()
