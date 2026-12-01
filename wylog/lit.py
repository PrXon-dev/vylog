import sys

src = open(sys.argv[1], 'r', encoding='utf-8').read()
out = ','.join(str(ord(c)) for c in src)
print(out)
