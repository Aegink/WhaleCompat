#!/usr/bin/env python3
"""Generate the 1024x1024 WhaleCompat app icon with only the Python stdlib.

The raster is a simple vector-style mark: a deep-ocean-to-cyan vertical
gradient, a rounded white whale with a tail and a water spout, and two
light-cyan wave lines.  It is a build-time, git-ignored artifact
(Sources/App/Assets.xcassets/AppIcon.appiconset/icon-1024.png); a clean clone
does not require the PNG to be tracked.

Run:
    python3 Scripts/generate_appicon.py
    python3 Scripts/generate_appicon.py --check
"""

from __future__ import annotations

import argparse
import math
import struct
import sys
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_OUTPUT = (
    ROOT / "Sources" / "App" / "Assets.xcassets" / "AppIcon.appiconset" / "icon-1024.png"
)

SIZE = 1024

# Palette (RGB).
TOP = (9, 30, 66)        # deep ocean blue
BOTTOM = (16, 178, 202)  # cyan
WHITE = (244, 250, 255)
BELLY = (214, 238, 248)
WAVE = (198, 240, 250)
EYE = (12, 34, 60)


class Canvas:
    def __init__(self, size: int = SIZE):
        self.s = size
        # Each row is a mutable bytearray of RGBA bytes.
        self.rows = [bytearray(size * 4) for _ in range(size)]
        self._paint_background()

    def _paint_background(self) -> None:
        s = self.s
        for y, row in enumerate(self.rows):
            t = y / (s - 1)
            r = int(TOP[0] + (BOTTOM[0] - TOP[0]) * t)
            g = int(TOP[1] + (BOTTOM[1] - TOP[1]) * t)
            b = int(TOP[2] + (BOTTOM[2] - TOP[2]) * t)
            # Fill the whole row with the vertical gradient.
            pixel = bytes((r, g, b, 255))
            row[:] = pixel * s

    def blend(self, x: int, y: int, color: tuple[int, int, int], alpha: float) -> None:
        if alpha <= 0.0:
            return
        if 0 <= x < self.s and 0 <= y < self.s:
            row = self.rows[y]
            i = x * 4
            a = max(0.0, min(1.0, alpha))
            ia = 1.0 - a
            row[i] = int(color[0] * a + row[i] * ia)
            row[i + 1] = int(color[1] * a + row[i + 1] * ia)
            row[i + 2] = int(color[2] * a + row[i + 2] * ia)
            row[i + 3] = 255

    def fill_ellipse(
        self,
        cx: float,
        cy: float,
        rx: float,
        ry: float,
        color: tuple[int, int, int],
        alpha: float = 1.0,
    ) -> None:
        """Filled ellipse with one-pixel horizontal edge anti-aliasing."""
        y0 = max(0, int(math.floor(cy - ry)) - 1)
        y1 = min(self.s - 1, int(math.ceil(cy + ry)) + 1)
        for y in range(y0, y1 + 1):
            dy = (y + 0.5 - cy) / ry
            if abs(dy) >= 1.0:
                continue
            half = rx * math.sqrt(max(0.0, 1.0 - dy * dy))
            left = cx - half
            right = cx + half
            xi0 = max(0, int(math.floor(left)))
            xi1 = min(self.s - 1, int(math.ceil(right)))
            # Interior opaque span.
            for x in range(xi0, xi1 + 1):
                # Edge coverage based on distance of pixel center to the
                # analytic boundary; only the first/last pixel need AA.
                coverage = 1.0
                px = x + 0.5
                if px < left:
                    coverage = max(0.0, min(1.0, px - left + 0.5))
                elif px > right:
                    coverage = max(0.0, min(1.0, right - px + 0.5))
                self.blend(x, y, color, alpha * coverage)

    def fill_polygon(
        self, points: list[tuple[float, float]], color: tuple[int, int, int], alpha: float = 1.0
    ) -> None:
        """Scanline polygon fill with simple edge coverage (hard edges)."""
        ys = [p[1] for p in points]
        y0 = max(0, int(math.floor(min(ys))))
        y1 = min(self.s - 1, int(math.ceil(max(ys))))
        n = len(points)
        for y in range(y0, y1 + 1):
            yy = y + 0.5
            xs: list[float] = []
            for i in range(n):
                x1, y1p = points[i]
                x2, y2p = points[(i + 1) % n]
                if (y1p <= yy < y2p) or (y2p <= yy < y1p):
                    t = (yy - y1p) / (y2p - y1p)
                    xs.append(x1 + t * (x2 - x1))
            xs.sort()
            for k in range(0, len(xs) - 1, 2):
                xa, xb = xs[k], xs[k + 1]
                for x in range(max(0, int(math.ceil(xa))), min(self.s, int(math.floor(xb)) + 1)):
                    self.blend(x, y, color, alpha)

    def stroke_segment(
        self,
        x0: float,
        y0: float,
        x1: float,
        y1: float,
        width: float,
        color: tuple[int, int, int],
        alpha: float = 1.0,
    ) -> None:
        """Thick line via per-pixel distance to the segment (small bbox)."""
        pad = width / 2 + 1
        xa = max(0, int(min(x0, x1) - pad))
        xb = min(self.s - 1, int(max(x0, x1) + pad))
        ya = max(0, int(min(y0, y1) - pad))
        yb = min(self.s - 1, int(max(y0, y1) + pad))
        dx, dy = x1 - x0, y1 - y0
        length2 = dx * dx + dy * dy or 1e-9
        for y in range(ya, yb + 1):
            for x in range(xa, xb + 1):
                px, py = x + 0.5, y + 0.5
                t = ((px - x0) * dx + (py - y0) * dy) / length2
                t = max(0.0, min(1.0, t))
                cxp, cyp = x0 + t * dx, y0 + t * dy
                dist = math.hypot(px - cxp, py - cyp)
                half = width / 2
                if dist <= half:
                    coverage = 1.0
                    if dist > half - 1.0:
                        coverage = max(0.0, half - dist)
                    self.blend(x, y, color, alpha * coverage)

    def stroke_quadratic(
        self,
        p0: tuple[float, float],
        p1: tuple[float, float],
        p2: tuple[float, float],
        width: float,
        color: tuple[int, int, int],
        alpha: float = 1.0,
        steps: int = 24,
    ) -> None:
        prev = p0
        for i in range(1, steps + 1):
            t = i / steps
            mt = 1 - t
            x = mt * mt * p0[0] + 2 * mt * t * p1[0] + t * t * p2[0]
            y = mt * mt * p0[1] + 2 * mt * t * p1[1] + t * t * p2[1]
            self.stroke_segment(prev[0], prev[1], x, y, width, color, alpha)
            prev = (x, y)

    def wave(
        self,
        base_y: float,
        amp: float,
        wavelength: float,
        phase: float,
        thickness: float,
        color: tuple[int, int, int],
        alpha: float,
    ) -> None:
        """A horizontal sine wave band drawn column by column."""
        for x in range(self.s):
            y = base_y + amp * math.sin((x / wavelength) * 2 * math.pi + phase)
            top = int(y - thickness / 2)
            for yy in range(top, top + int(thickness) + 1):
                if 0 <= yy < self.s:
                    self.blend(x, yy, color, alpha)

    def draw_whale(self) -> None:
        # Tail fluke (behind body), two rounded triangles.
        self.fill_polygon(
            [(742, 500), (862, 404), (824, 520), (884, 600), (748, 588)],
            WHITE,
        )
        # Main rounded body.
        self.fill_ellipse(486, 566, 306, 168, WHITE)
        # Rounded head overlap to keep the nose smooth.
        self.fill_ellipse(300, 548, 132, 128, WHITE)
        # Belly shading.
        self.fill_ellipse(470, 628, 250, 86, BELLY, alpha=0.55)
        # Eye.
        self.fill_ellipse(262, 520, 17, 17, EYE)
        self.fill_ellipse(256, 514, 5, 5, WHITE)
        # Mouth / smile arc.
        self.stroke_quadratic(
            (238, 578), (292, 612), (356, 584), width=10, color=EYE, alpha=0.55
        )
        # Water spout above the head: three arcs.
        self.stroke_quadratic(
            (286, 430), (268, 352), (300, 300), width=16, color=WAVE, alpha=0.9
        )
        self.stroke_quadratic(
            (322, 424), (330, 344), (318, 286), width=14, color=WAVE, alpha=0.8
        )
        self.stroke_quadratic(
            (356, 432), (384, 366), (372, 318), width=12, color=WAVE, alpha=0.7
        )
        # Small droplets.
        for dx, dy, r in [(296, 286, 10), (322, 270, 8), (374, 304, 7), (262, 318, 7)]:
            self.fill_ellipse(dx, dy, r, r, WAVE, alpha=0.85)

    def draw_waves(self) -> None:
        # Two soft wave lines near the bottom.
        self.wave(838, 20, 256, 0.4, 14, WAVE, 0.55)
        self.wave(892, 16, 220, 2.1, 10, WAVE, 0.4)

    def encode_png(self) -> bytes:
        raw = b"".join(b"\x00" + bytes(row) for row in self.rows)

        def chunk(tag: bytes, data: bytes) -> bytes:
            return (
                struct.pack(">I", len(data))
                + tag
                + data
                + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
            )

        png = b"\x89PNG\r\n\x1a\n"
        png += chunk(
            b"IHDR",
            struct.pack(">IIBBBBB", self.s, self.s, 8, 6, 0, 0, 0),
        )
        png += chunk(b"IDAT", zlib.compress(raw, 9))
        png += chunk(b"IEND", b"")
        return png


def generate(output: Path = DEFAULT_OUTPUT) -> Path:
    output.parent.mkdir(parents=True, exist_ok=True)
    canvas = Canvas()
    canvas.draw_waves()
    canvas.draw_whale()
    data = canvas.encode_png()
    output.write_bytes(data)
    return output


def verify_png(path: Path) -> tuple[int, int]:
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG signature")
    # First chunk must be IHDR.
    length = struct.unpack(">I", data[8:12])[0]
    if data[12:16] != b"IHDR":
        raise ValueError("missing IHDR")
    width, height = struct.unpack(">II", data[16:24])
    if length != 13:
        raise ValueError("invalid IHDR length")
    if (width, height) != (SIZE, SIZE):
        raise ValueError(f"expected {SIZE}x{SIZE}, got {width}x{height}")
    # Ensure IDAT stream decompresses to the expected scanline length.
    pos = 8
    idat = b""
    saw_iend = False
    while pos < len(data):
        clen = struct.unpack(">I", data[pos:pos + 4])[0]
        tag = data[pos + 4:pos + 8]
        payload = data[pos + 8:pos + 8 + clen]
        if tag == b"IDAT":
            idat += payload
        elif tag == b"IEND":
            saw_iend = True
        pos += 12 + clen
    if not saw_iend:
        raise ValueError("missing IEND")
    raw = zlib.decompress(idat)
    expected = SIZE * (1 + SIZE * 4)
    if len(raw) != expected:
        raise ValueError(f"decompressed length {len(raw)} != {expected}")
    return width, height


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--check", action="store_true", help="verify existing PNG")
    args = parser.parse_args(argv)

    if args.check:
        if not args.output.exists():
            print(f"[icon] missing (run generator): {args.output}")
            return 1
        w, h = verify_png(args.output)
        print(f"[icon] OK {w}x{h}: {args.output}")
        return 0

    path = generate(args.output)
    w, h = verify_png(path)
    print(f"[icon] wrote {path} ({path.stat().st_size} bytes, {w}x{h})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
