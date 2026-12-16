"""Fails if any SwiftUI container in Sources/App.swift has more than 10 direct children.
Older Swift (still common on Macs) cannot compile that; the CI Swift is newer and would not notice."""
import re, sys

src = open("Sources/App.swift").read().splitlines()
openers = re.compile(r"\b(VStack|HStack|ZStack|Group|ScrollView|Form|List|Section)\b[^{]*\{\s*$|@ViewBuilder.*\{\s*$|var body: some (View|Scene) \{\s*$")
bad = []
for i, line in enumerate(src):
    if not openers.search(line):
        continue
    depth, children, j = 0, 0, i
    base = len(line) - len(line.lstrip())
    for j in range(i + 1, len(src)):
        text = src[j]
        stripped = text.strip()
        if not stripped or stripped.startswith("//"):
            continue
        indent = len(text) - len(text.lstrip())
        if indent <= base and stripped.startswith("}"):
            break
        if indent == base + 4 and not stripped.startswith(("}", ".", ")")):
            children += 1
    if children > 10:
        bad.append((i + 1, children))
for line, n in bad:
    print(f"Sources/App.swift:{line}: {n} direct children (max 10)")
sys.exit(1 if bad else 0)
