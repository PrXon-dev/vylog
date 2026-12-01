import io, subprocess, time, sys

# Compare a Python subset program (wylog dialect) against CPython.
# Dialect: print x   (no parens needed), if/while/else with no colon,
# indent = body. Everything else is Python.

def to_py(src):
    out = []
    for ln in src.split("\n"):
        t = ln.strip()
        if t.startswith("print "):
            ln = ln.replace("print ", "print(", 1) + ")"
            t = ln.strip()
        if t.startswith("while ") or t.startswith("if ") or t == "else":
            ln = ln + ":"
        out.append(ln)
    return "\n".join(out)


def run_vy(src, exe="../src/vylog.exe", verbose=False):
    io.open("t1.py", "w", encoding="utf-8", newline="\n").write(src + "\n")
    r = subprocess.run([exe, "wylog.vy"], capture_output=True, text=True, timeout=600)
    if verbose:
        sys.stderr.write(r.stdout[-2000:])
    for line in r.stdout.split("\n"):
        if "output:" in line:
            return " ".join(line.split("output:", 1)[1].split())
    i = r.stdout.find("compile error")
    if i >= 0:
        return "ERR:" + r.stdout[i:i + 100].replace("\n", " ")
    return "ERR:no-output"


def run_py(src):
    io.open("_cmp.py", "w", encoding="utf-8", newline="\n").write(to_py(src) + "\n")
    r = subprocess.run(["python", "_cmp.py"], capture_output=True, text=True)
    if r.returncode != 0:
        return "PYERR:" + r.stderr.strip().split("\n")[-1][:60]
    return " ".join(r.stdout.split())


CASES = [
    ("arith", "print 1 + 2 * 3"),
    ("vars", "a = 2\nb = 3\nprint a + b * 4"),
    ("while-ct", "i = 0\nwhile i < 5\n  print i\n  i = i + 1"),
    ("if-else", "i = 0\nwhile i < 5\n  if i < 3\n    print 1\n  else\n    print 2\n  i = i + 1"),
    ("sum", "n = 10\ns = 0\ni = 1\nwhile i < n\n  s = s + i\n  i = i + 1\nprint s"),
    ("nested", "i = 0\nwhile i < 3\n  j = 0\n  while j < 3\n    print j\n    j = j + 1\n  i = i + 1"),
    ("prec", "a = 7\nb = 2\nprint a * b + 1\nprint a + b * 3"),
    ("if-false", "if 5 < 2\n  print 1\n  print 2\nprint 3"),
    ("elseonly", "if 1 < 2\n  print 8\nelse\n  print 9\nprint 4"),
    ("elif-like", "i = 0\nwhile i < 4\n  if i < 2\n    print 10\n  else\n    print 20\n  i = i + 1"),
    ("multi", "a = 1\nb = 2\nc = 3\nprint a + b + c"),
    ("ge-le", "i = 0\nwhile i < 5\n  if i >= 2\n    print 1\n  else\n    print 0\n  i = i + 1"),
    ("le", "i = 0\nwhile i < 5\n  if i <= 2\n    print 1\n  else\n    print 0\n  i = i + 1"),
    ("ne", "i = 0\nwhile i < 4\n  if i != 2\n    print 1\n  else\n    print 0\n  i = i + 1"),
    ("eq", "i = 0\nwhile i < 4\n  if i == 2\n    print 1\n  else\n    print 0\n  i = i + 1"),
    ("pi", "n = 8\ns = 0\ni = 0\nwhile i < n\n  s = s + 4\n  i = i + 1\nprint s"),
    ("dbl", "i = 0\nwhile i < 3\n  j = 0\n  while j < 4\n    if j < 2\n      print 1\n    else\n      print 2\n    j = j + 1\n  i = i + 1"),
]

if __name__ == "__main__":
    only = sys.argv[1] if len(sys.argv) > 1 else None
    ok = 0
    tot = 0
    for name, src in CASES:
        if only and only != name:
            continue
        tot += 1
        exp = run_py(src)
        got = run_vy(src, verbose=(only == name))
        st = "OK  " if got == exp else "FAIL"
        if got == exp:
            ok += 1
        print(f"{st} {name:10s} got=[{got}]  py=[{exp}]")
    print(f"\n{ok}/{tot} pass")
