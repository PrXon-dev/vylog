import subprocess, re, statistics, sys
EXE='./src/vylog.exe'
def run(args, f, reps=11):
    vals=[]; steps=None
    for _ in range(reps):
        p=subprocess.run([EXE]+args+[f],capture_output=True,text=True,errors='ignore')
        m=re.search(r'wall \(us\):\s*(\d+)',p.stdout)
        e=re.search(r'elapsed \(ns\):\s*(\d+)',p.stdout)
        s=re.search(r'steps:\s*(\d+)',p.stdout)
        if m: vals.append(int(m.group(1)))
        if e: 
            pass
        if s: steps=int(s.group(1))
    if not vals: return None
    vals.sort()
    return vals[0], statistics.median(vals)
for f in sys.argv[1:]:
    print("==",f)
    for w in [1,2,3,4]:
        r=run(['-pfw=%d'%w], f)
        if r: print("  pfw=%d  min=%dus  med=%dus"%(w,r[0],r[1]))
