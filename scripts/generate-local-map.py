"""Rebuild the offline dot map from Natural Earth public domain data.

python3 scripts/generate-local-map.py ne_110m_land.zip ne_50m_admin_0_countries.zip
https://www.naturalearthdata.com/downloads/110m-physical-vectors/110m-land/
https://www.naturalearthdata.com/downloads/50m-cultural-vectors/50m-admin-0-countries-2/
"""

import json
import math
from pathlib import Path
import struct
import sys
from zipfile import ZipFile

COLUMNS = 288
STEP = 360 / COLUMNS
NORTH = 83


def coastline(data):
    offset = 100
    while offset < len(data):
        size = struct.unpack_from(">i", data, offset + 4)[0] * 2
        start = offset + 8
        offset = start + size
        assert struct.unpack_from("<i", data, start)[0] == 5  # Polygon
        parts, count = struct.unpack_from("<ii", data, start + 36)
        indices = struct.unpack_from(f"<{parts}i", data, start + 44) + (count,)
        points = list(struct.iter_unpack("<dd", data[start + 44 + parts * 4:offset]))
        for a, b in zip(indices, indices[1:]):
            yield points[a:b]


def scanlines(data):
    # Scan each latitude once and encode consecutive land dots as start/end pairs.
    rows = [[] for _ in range(int((NORTH + 58) / STEP))]
    for ring in coastline(data):
        for (x, y), (u, v) in zip(ring, ring[1:]):
            first = max(0, math.ceil((NORTH - max(y, v)) / STEP))
            last = min(len(rows), math.ceil((NORTH - min(y, v)) / STEP))
            for i in range(first, last):
                rows[i].append(x + (NORTH - i * STEP - y) * (u - x) / (v - y))
    for i, row in enumerate(rows):
        assert len(row) % 2 == 0
        runs = []
        for lon in sorted(row):
            col = min(COLUMNS, max(0, math.ceil((lon + 180) / STEP - (i % 2) / 2)))
            if runs and runs[-1] == col:
                runs.pop()
            else:
                runs.append(col)
        yield runs


def labels(data):
    count, header, length = struct.unpack_from("<IHH", data, 4)
    fields = {}
    start = 1
    for i in range(32, header - 1, 32):
        name = data[i:i + 11].rstrip(b"\0").decode("ascii")
        size = data[i + 16]
        fields[name] = slice(start, start + size)
        start += size
    centers = {}
    for i in range(count):
        pos = header + i * length
        row = data[pos:pos + length]
        code = row[fields["ISO_A2_EH"]].strip(b" \0").decode("ascii")
        if len(code) == 2 and code.isalpha():
            centers[code] = [round(float(row[fields[key]]), 2) for key in ("LABEL_X", "LABEL_Y")]
    return centers


if __name__ == "__main__":
    with ZipFile(sys.argv[1]) as land, ZipFile(sys.argv[2]) as countries:
        rows = list(scanlines(land.read("ne_110m_land.shp")))
        centers = labels(countries.read("ne_50m_admin_0_countries.dbf"))
    world = dict(columns=COLUMNS, north=NORTH, rows=rows, centers=centers)
    target = Path(__file__).resolve().parents[1] / "macos/Local/WorldMap.json"
    target.write_text(json.dumps(world, sort_keys=True, separators=(",", ":")) + "\n", encoding="utf-8")
