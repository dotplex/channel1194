#!/usr/bin/env python3
"""Draw the app icon and Top Shelf images into the asset catalogue.

Writes App/Assets.xcassets/App Icon & Top Shelf Image.brandassets with the
structure of Xcode's tvOS app template: a layered small and large app icon
(Front, Middle and Back layers) and the Top Shelf and wide Top Shelf images.

The artwork is the number 1194 on a seven-segment display, like the channel
display of a set-top box. The Back layer is a dark vertical gradient, the
Middle layer holds every segment of the four digit positions in a dim colour
and the Front layer holds the lit segments. The Top Shelf images show the same
display flattened onto the background. All shapes are geometry; no font is
used. The output depends only on the constants below, so a run reproduces the
same files byte for byte.

Uses only the Python standard library. Overwrites what is there.

Usage: make-icons.py [--preview FOLDER]

With --preview, also writes flattened pictures of the icon and of the Top
Shelf images into FOLDER, for looking at the result.
"""

import argparse
import json
import math
import os
import struct
import zlib

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
CATALOGUE = os.path.join(os.path.dirname(SCRIPT_DIR), "App", "Assets.xcassets")
BRAND_ASSETS = os.path.join(CATALOGUE, "App Icon & Top Shelf Image.brandassets")

BACKGROUND_TOP = (0x0F, 0x16, 0x14)
BACKGROUND_BOTTOM = (0x08, 0x0B, 0x0A)
# The background gradient spans only a few steps per channel and would show
# bands, so it is dithered with an ordered 8x8 Bayer pattern: no randomness,
# and each pixel is at most one step from the exact gradient.
DITHER_SIZE = 8
UNLIT = (0x14, 0x22, 0x1B)
LIT = (0x52, 0xE0, 0x8A)

TEXT = "1194"

# Proportions. The digit height is a share of the image height; the others are
# shares of the digit height or width.
DIGIT_HEIGHT = 0.40
DIGIT_WIDTH = 0.52        # of the digit height
THICKNESS = 0.13          # of the digit height
SEGMENT_GAP = 0.022       # of the digit height, measured across the diagonal joins
DIGIT_SPACING = 0.45      # of the digit width

# Sub-rows sampled per pixel row. Coverage along a row is computed exactly.
SUBSAMPLES = 8

# Segment names as usual: a top, b upper right, c lower right, d bottom,
# e lower left, f upper left, g middle.
DIGITS = {
    "0": "abcdef", "1": "bc", "2": "abdeg", "3": "abcdg", "4": "bcfg",
    "5": "acdfg", "6": "acdefg", "7": "abc", "8": "abcdefg", "9": "abcdfg",
}

INFO = {"author": "xcode", "version": 1}


def png(path, width, height, rows, alpha):
    """Write a PNG from an iterable of raw rows (RGB or RGBA bytes)."""
    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    compressor = zlib.compressobj(6)
    data = b"".join(compressor.compress(b"\x00" + row) for row in rows) + compressor.flush()
    header = struct.pack(">IIBBBBB", width, height, 8, 6 if alpha else 2, 0, 0, 0)
    with open(path, "wb") as file:
        file.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", data) + chunk(b"IEND", b""))


def segment(x0, y0, x1, y1, half):
    """A bar from (x0, y0) to (x1, y1), axis-parallel, with mitred ends, as a hexagon."""
    if y0 == y1:
        return [(x0, y0), (x0 + half, y0 - half), (x1 - half, y0 - half),
                (x1, y0), (x1 - half, y0 + half), (x0 + half, y0 + half)]
    return [(x0, y0), (x0 + half, y0 + half), (x0 + half, y1 - half),
            (x0, y1), (x0 - half, y1 - half), (x0 - half, y0 + half)]


def digit_segments(left, top, height):
    """The seven segment polygons of one digit position, by name."""
    width = DIGIT_WIDTH * height
    half = THICKNESS * height / 2
    # Shortening each end along its axis by gap/sqrt(2) leaves the gap across the 45-degree joins.
    trim = SEGMENT_GAP * height / math.sqrt(2)
    xl, xr = left + half, left + width - half
    yt, ym, yb = top + half, top + height / 2, top + height - half

    def across(y):
        return segment(xl + trim, y, xr - trim, y, half)

    def down(x, ya, yb_):
        return segment(x, ya + trim, x, yb_ - trim, half)

    return {
        "a": across(yt), "g": across(ym), "d": across(yb),
        "f": down(xl, yt, ym), "b": down(xr, yt, ym),
        "e": down(xl, ym, yb), "c": down(xr, ym, yb),
    }


def display(width, height):
    """Polygons of all segments and of the lit ones, for an image of this size."""
    digit_height = DIGIT_HEIGHT * height
    digit_width = DIGIT_WIDTH * digit_height
    spacing = DIGIT_SPACING * digit_width
    total = len(TEXT) * digit_width + (len(TEXT) - 1) * spacing
    left = (width - total) / 2
    top = (height - digit_height) / 2
    every, lit = [], []
    for index, character in enumerate(TEXT):
        segments = digit_segments(left + index * (digit_width + spacing), top, digit_height)
        every.extend(segments.values())
        lit.extend(segments[name] for name in DIGITS[character])
    return every, lit


def span(polygon, y):
    """The x interval where the horizontal line at y crosses a convex polygon, or None."""
    xs = []
    count = len(polygon)
    for i in range(count):
        (xa, ya), (xb, yb) = polygon[i], polygon[(i + 1) % count]
        if ya == yb or y < min(ya, yb) or y > max(ya, yb):
            continue
        xs.append(xa + (y - ya) * (xb - xa) / (yb - ya))
    if len(xs) < 2:
        return None
    return min(xs), max(xs)


class Coverage:
    """Anti-aliased coverage of a set of polygons, one pixel row at a time."""

    def __init__(self, polygons, width):
        self.polygons = [(p, min(y for _, y in p), max(y for _, y in p)) for p in polygons]
        self.width = width
        self.top = min(low for _, low, _ in self.polygons)
        self.bottom = max(high for _, _, high in self.polygons)

    def row(self, y):
        """(start, values): coverage between 0 and 1 for pixels start.., or None if empty."""
        if y + 1 <= self.top or y >= self.bottom:
            return None
        weight = 1 / SUBSAMPLES
        intervals = []
        for k in range(SUBSAMPLES):
            sy = y + (k + 0.5) / SUBSAMPLES
            for polygon, low, high in self.polygons:
                if low <= sy <= high:
                    found = span(polygon, sy)
                    if found and found[1] > found[0]:
                        intervals.append(found)
        if not intervals:
            return None
        start = max(0, math.floor(min(a for a, _ in intervals)))
        end = min(self.width, math.ceil(max(b for _, b in intervals)))
        # Fully covered pixels go into a difference array, partly covered ones directly.
        values = [0.0] * (end - start + 1)
        steps = [0.0] * (end - start + 1)
        for a, b in intervals:
            first, last = math.floor(a), math.floor(b)
            if first == last:
                values[first - start] += (b - a) * weight
                continue
            values[first - start] += (first + 1 - a) * weight
            if b > last:
                values[last - start] += (b - last) * weight
            steps[first + 1 - start] += weight
            steps[last - start] -= weight
        running = 0.0
        for i in range(len(values)):
            running += steps[i]
            values[i] += running
        return start, values[:end - start]


def alpha(value):
    return max(0, min(255, round(value * 255)))


def bayer(size):
    """The ordered-dither matrix of a power-of-two size, with the values 0 to size*size - 1."""
    matrix = [[0]]
    while len(matrix) < size:
        matrix = ([[4 * v for v in row] + [4 * v + 2 for v in row] for row in matrix]
                  + [[4 * v + 3 for v in row] + [4 * v + 1 for v in row] for row in matrix])
    return matrix


BAYER = bayer(DITHER_SIZE)


def background(y, width, height):
    """Row y of the dithered background gradient, as RGB bytes."""
    share = y / (height - 1) if height > 1 else 0
    exact = [t + (b - t) * share for t, b in zip(BACKGROUND_TOP, BACKGROUND_BOTTOM)]
    levels = DITHER_SIZE * DITHER_SIZE
    # The pattern repeats every DITHER_SIZE pixels along the row.
    pattern = bytes(math.floor(value + (threshold + 0.5) / levels)
                    for threshold in BAYER[y % DITHER_SIZE] for value in exact)
    repeats, remainder = divmod(width, DITHER_SIZE)
    return pattern * repeats + pattern[:remainder * 3]


def blend(under, over, a):
    return bytes((u * (255 - a) + o * a + 127) // 255 for u, o in zip(under, over))


def layer_rows(polygons, colour, width, height):
    """Rows of a transparent layer with the polygons filled in `colour`."""
    coverage = Coverage(polygons, width)
    blank = b"\x00\x00\x00\x00" * width
    solid = bytes(colour) + b"\xff"
    for y in range(height):
        found = coverage.row(y)
        if found is None:
            yield blank
            continue
        start, values = found
        row = bytearray(blank)
        for i, value in enumerate(values):
            a = alpha(value)
            if a == 255:
                row[(start + i) * 4:(start + i + 1) * 4] = solid
            elif a:
                # Straight alpha: the edge keeps the segment's colour.
                row[(start + i) * 4:(start + i + 1) * 4] = bytes(colour) + bytes((a,))
        yield bytes(row)


def flat_rows(width, height):
    """Opaque rows: background, unlit and lit segments composited as the layers are."""
    every, lit = display(width, height)
    all_coverage, lit_coverage = Coverage(every, width), Coverage(lit, width)
    for y in range(height):
        row = bytearray(background(y, width, height))
        found = all_coverage.row(y)
        if found is not None:
            lit_start, lit_values = lit_coverage.row(y) or (0, [])
            start, values = found
            for i, value in enumerate(values):
                x = start + i
                a = alpha(value)
                if not a:
                    continue
                colour = blend(row[x * 3:x * 3 + 3], UNLIT, a)
                j = x - lit_start
                if 0 <= j < len(lit_values):
                    b = alpha(lit_values[j])
                    if b:
                        colour = blend(colour, LIT, b)
                row[x * 3:x * 3 + 3] = colour
        yield bytes(row)


def write_json(path, value):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as file:
        json.dump(value, file, indent=2)
        file.write("\n")


def imageset(folder, base_name, size, scales, draw):
    """An imageset of one image at each scale; `draw(path, width, height)` writes it."""
    width, height = size
    images = []
    for scale in scales:
        name = f"{base_name}@{scale}x.png" if scale > 1 else f"{base_name}.png"
        os.makedirs(folder, exist_ok=True)
        draw(os.path.join(folder, name), width * scale, height * scale)
        images.append({"filename": name, "idiom": "tv", "scale": f"{scale}x"})
    write_json(os.path.join(folder, "Contents.json"), {"images": images, "info": INFO})


def back(path, width, height):
    png(path, width, height, (background(y, width, height) for y in range(height)), alpha=False)


def middle(path, width, height):
    every, _ = display(width, height)
    png(path, width, height, layer_rows(every, UNLIT, width, height), alpha=True)


def front(path, width, height):
    _, lit = display(width, height)
    png(path, width, height, layer_rows(lit, LIT, width, height), alpha=True)


def flat(path, width, height):
    png(path, width, height, flat_rows(width, height), alpha=False)


def imagestack(name, size, scales):
    folder = os.path.join(BRAND_ASSETS, f"{name}.imagestack")
    layers = [("Front", front), ("Middle", middle), ("Back", back)]
    for layer, draw in layers:
        layer_folder = os.path.join(folder, f"{layer}.imagestacklayer")
        imageset(os.path.join(layer_folder, "Content.imageset"), layer, size, scales, draw)
        write_json(os.path.join(layer_folder, "Contents.json"), {"info": INFO})
    write_json(os.path.join(folder, "Contents.json"),
               {"info": INFO, "layers": [{"filename": f"{layer}.imagestacklayer"} for layer, _ in layers]})


def main():
    parser = argparse.ArgumentParser(description="Draw the app icon and Top Shelf images.")
    parser.add_argument("--preview", metavar="FOLDER", help="also write flattened previews into FOLDER")
    arguments = parser.parse_args()

    write_json(os.path.join(CATALOGUE, "Contents.json"), {"info": INFO})
    imagestack("App Icon", (400, 240), [1, 2])
    imagestack("App Icon - App Store", (1280, 768), [1])
    imageset(os.path.join(BRAND_ASSETS, "Top Shelf Image.imageset"), "Top Shelf Image", (1920, 720), [1, 2], flat)
    imageset(os.path.join(BRAND_ASSETS, "Top Shelf Image Wide.imageset"), "Top Shelf Image Wide", (2320, 720), [1, 2], flat)
    write_json(os.path.join(BRAND_ASSETS, "Contents.json"), {
        "assets": [
            {"filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"},
            {"filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"},
            {"filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"},
            {"filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"},
        ],
        "info": INFO,
    })

    if arguments.preview:
        os.makedirs(arguments.preview, exist_ok=True)
        # The icon's digit height has the same share of the image height as the
        # Top Shelf images', so the flattened drawing is the composited layers.
        flat(os.path.join(arguments.preview, "App Icon.png"), 1280, 768)
        flat(os.path.join(arguments.preview, "Top Shelf Image.png"), 1920, 720)
        flat(os.path.join(arguments.preview, "Top Shelf Image Wide.png"), 2320, 720)


if __name__ == "__main__":
    main()
