import sys

src = open(sys.argv[1], 'r', encoding='utf-8').read()
if not sys.argv[2:]:
    out = []
    for i in range(0, len(src), 32):
        chunk = src[i:i+32]
        out.append('"' + ''.join('\\x%02x' % ord(c) for c in chunk) + '"')
    print(','.join(out))
    sys.exit(0)
name = sys.argv[2]
with open(name, 'w', encoding='utf-8') as f:
    f.write('var ' + sys.argv[3] + ' = [' if len(sys.argv) > 3 else '')
    parts = []
    for i in range(0, len(src), 400):
        chunk = src[i:i+400]
        parts.append(','.join(str(ord(c)) for c in chunk))
    f.write(','.join(parts))
    if len(sys.argv) > 3:
        f.write(']\n')
print(len(src))
