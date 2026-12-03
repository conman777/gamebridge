#!/usr/bin/env python3
"""Generate the app's original geometric icon using only Python's standard library."""
import argparse
from pathlib import Path
import struct
import zlib


def capsule(x, y, left, top, right, bottom, radius):
    dx = max(left + radius - x, 0, x - (right - radius))
    dy = max(top + radius - y, 0, y - (bottom - radius))
    return dx * dx + dy * dy <= radius * radius


def pixel(x, y):
    if not capsule(x, y, .035, .035, .965, .965, .20):
        return (0, 0, 0, 0)
    color = (int(12 + 12 * (1 - y)), int(25 + 38 * (1 - y)), int(53 + 60 * (1 - y)), 255)
    if capsule(x, y, .16, .30, .84, .71, .15):
        color = (225, 240, 253, 255)
    if capsule(x, y, .32, .56, .68, .78, .07):
        color = (int(12 + 12 * (1 - y)), int(25 + 38 * (1 - y)), int(53 + 60 * (1 - y)), 255)
    if (.28 <= x <= .32 and .40 <= y <= .56) or (.22 <= x <= .38 and .46 <= y <= .50):
        color = (29, 68, 122, 255)
    if (x - .70) ** 2 + (y - .44) ** 2 <= .035 ** 2:
        color = (19, 140, 195, 255)
    if (x - .63) ** 2 + (y - .53) ** 2 <= .035 ** 2:
        color = (25, 185, 162, 255)
    return color


def png(size):
    raw = bytearray()
    samples = 2
    for y in range(size):
        raw.append(0)
        for x in range(size):
            colors = [pixel((x + (sx + .5) / samples) / size,
                            (y + (sy + .5) / samples) / size)
                      for sy in range(samples) for sx in range(samples)]
            raw.extend(sum(c[channel] for c in colors) // len(colors) for channel in range(4))
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data) & 0xffffffff)
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', size, size, 8, 6, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(bytes(raw), 9)) + chunk(b'IEND', b''))


def create_icon(destination):
    entries = []
    for kind, size in ((b'icp4', 16), (b'icp5', 32), (b'icp6', 64),
                       (b'ic07', 128), (b'ic08', 256), (b'ic09', 512), (b'ic10', 1024)):
        data = png(size)
        entries.append(kind + struct.pack('>I', len(data) + 8) + data)
    contents = b''.join(entries)
    Path(destination).write_bytes(b'icns' + struct.pack('>I', len(contents) + 8) + contents)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('destination', type=Path)
    create_icon(parser.parse_args().destination)
