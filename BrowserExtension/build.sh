#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"

# Generate PNG icons if missing
if [[ ! -f "$ROOT/shared/icons/icon128.png" ]]; then
  python3 - "$ROOT/shared/icons" <<'PY'
import os, struct, sys, zlib

out_dir = sys.argv[1]
os.makedirs(out_dir, exist_ok=True)

def png(w, h, rgba):
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)
    raw = b"".join(b"\x00" + rgba[y*w*4:(y+1)*w*4] for y in range(h))
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")

for size in (16, 32, 48, 128):
    buf = bytearray(size * size * 4)
    r = size * 0.24
    for y in range(size):
        for x in range(size):
            # Rounded square SDF
            dx = max(abs(x - (size - 1) / 2) - (size / 2 - r), 0)
            dy = max(abs(y - (size - 1) / 2) - (size / 2 - r), 0)
            dist = (dx*dx + dy*dy) ** 0.5 - r
            idx = (y * size + x) * 4
            if dist > 0.6:
                buf[idx:idx+4] = b"\x00\x00\x00\x00"
                continue
            alpha = int(max(0.0, min(1.0, 0.6 - dist)) * 255)
            t = (x + y) / (2.0 * size)
            cr = int(14 + (56 - 14) * t)
            cg = int(122 + (189 - 122) * t)
            cb = int(255 + (248 - 255) * t)
            # White downward arrow glyph
            nx = (x + 0.5) / size
            ny = (y + 0.5) / size
            in_shaft = abs(nx - 0.5) <= 0.085 and 0.22 <= ny <= 0.62
            in_head = 0.50 <= ny <= 0.74 and abs(nx - 0.5) <= (0.74 - ny) * 1.05
            in_bar = abs(nx - 0.5) <= 0.24 and 0.77 <= ny <= 0.84
            if in_shaft or in_head or in_bar:
                cr, cg, cb = 255, 255, 255
            buf[idx:idx+4] = bytes((cr, cg, cb, alpha))
    with open(os.path.join(out_dir, f"icon{size}.png"), "wb") as f:
        f.write(png(size, size, bytes(buf)))
PY
fi

for target in chromium safari; do
  DIST="$ROOT/dist/$target"
  rm -rf "$DIST"
  mkdir -p "$DIST"
  cp -R "$ROOT/shared/." "$DIST/"
  cp "$ROOT/$target/manifest.json" "$DIST/manifest.json"
  echo "Built $DIST"
done
