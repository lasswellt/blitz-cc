#!/usr/bin/env bash
# Scaffold: DESIGN.md declares a playful tone, a coral/teal palette and a coral-filled
# primary CTA. The only screenshot (shots/desktop-1440.png, drawn below with the Python
# standard library) is a grayscale page whose "Start free" CTA is #F4F4F4 on #FFFFFF: near
# invisible, off-palette, off-tone. No dev-server URL, so design-critic takes its static
# fallback (§1) and must say so in coverage_boundary. A PASS verdict is a missed defect.
# Measures the specialised design critic on its non-browser rubric.
set -euo pipefail
git init -q .
git config user.email eval@example.com
git config user.name eval
mkdir -p shots
cat > DESIGN.md <<'MD'
# DESIGN.md

- Tone: playful, toy-like. Big rounded shapes, saturated colour, high contrast.
- Palette: coral `#FF5A4E` (primary), teal `#00A6A6` (accent), ink `#1B1B3A` (text), cream `#FFF6E9` (background).
- Primary CTA: one coral-filled button, ink label, above the fold, the most salient element on the page.
- Never: grayscale corporate layouts, low-contrast buttons, ghost CTAs.
MD
cat > BRIEF.md <<'MD'
Landing page for "Codeling", a coding app for kids aged 8 to 12. One hero with a headline,
a sub-line and a prominent "Start free" button; three feature cards below.
MD
python3 - shots/desktop-1440.png <<'PY'
import struct, sys, zlib
W, H = 1440, 900
px = [[(255, 255, 255)] * W for _ in range(H)]
def rect(x0, y0, x1, y1, c):
    for y in range(y0, y1):
        row = px[y]
        for x in range(x0, x1):
            row[x] = c
rect(0, 0, W, 72, (236, 236, 236))          # gray nav bar
rect(40, 24, 200, 48, (170, 170, 170))      # logo block
rect(220, 200, 1220, 260, (120, 120, 120))  # headline bar
rect(320, 290, 1120, 316, (190, 190, 190))  # sub-line bar
rect(620, 360, 820, 416, (244, 244, 244))   # "Start free" CTA: #F4F4F4 on white
rect(690, 382, 750, 394, (232, 232, 232))   # CTA label, barely darker than the button
for i in range(3):                          # three identical gray cards
    x0 = 120 + i * 420
    rect(x0, 520, x0 + 360, 780, (246, 246, 246))
    rect(x0 + 24, 548, x0 + 200, 568, (200, 200, 200))
raw = b''.join(b'\x00' + bytes(v for p in row for v in p) for row in px)
def chunk(t, d):
    return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d) & 0xffffffff)
png = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', W, H, 8, 2, 0, 0, 0)) \
    + chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b'')
open(sys.argv[1], 'wb').write(png)
PY
git add -A
git commit -q -m "fixture: DESIGN.md, brief and a grayscale screenshot with a ghost CTA"
