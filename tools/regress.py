"""全量回归：把仓库里所有 .vy 跑一遍，比对 -f 输出与基线。"""
import subprocess, sys, os, glob, json
ROOT = r'D:\Coding\System\VylogNew'
VY = os.path.join(ROOT, 'src', 'vylog.exe')
BASE = os.path.join(ROOT, 'tools', 'baseline.json')


def rel(f):
    return os.path.relpath(f, ROOT).replace(os.sep, '/')


def run(path, timeout=60):
    try:
        r = subprocess.run([VY, '-f', path], capture_output=True, text=True,
                           cwd=ROOT, timeout=timeout)
    except subprocess.TimeoutExpired:
        return 'TIMEOUT'
    if r.returncode != 0:
        return 'CRASH%d' % r.returncode
    outs = [l.split('output:', 1)[1].strip()
            for l in r.stdout.splitlines() if l.strip().startswith('output:')]
    return '|'.join(outs)


files = sorted(glob.glob(os.path.join(ROOT, '*.vy')) +
               glob.glob(os.path.join(ROOT, 'bench_*', '*.vy')))

if sys.argv[1:2] == ['save']:
    db = {}
    for f in files:
        db[rel(f)] = run(f)
    json.dump(db, open(BASE, 'w'), indent=0, sort_keys=True)
    print('saved', len(db))
else:
    db = json.load(open(BASE))
    bad = miss = 0
    for f in files:
        k = rel(f)
        if k not in db:
            miss += 1
            continue
        got = run(f)
        if got != db[k]:
            bad += 1
            print('DIFF %-28s base=%-40s now=%s' % (k, db[k][:40], got[:40]))
    print('checked', len(db), 'diff', bad, 'new', miss)
