#!/usr/bin/env python3
"""Builds Resources/Data/lightpollution from David Lorenz's Light Pollution Atlas 2025.

Source: https://djlorenz.github.io/astronomy/lp/ (artificial sky brightness at zenith, modelled
from VIIRS annual nighttime lights by the Earth Observation Group, Colorado School of Mines).
The author asks that these values are not presented as the Bortle scale: Zenith shows them as
zenith brightness (mag/arcsec²) and light pollution zone.

Each tile covers 5° x 5° at 1/120° (600 x 600 cells). The bytes are kept as the atlas encodes
them (a 2-byte first value, then 1-byte differences); only the gzip wrapper becomes raw deflate,
which Foundation decompresses without extra libraries.

Usage: scripts/make-lightpollution.py [tiles-dir]   (downloads missing tiles of the region below)
"""
import gzip, os, sys, urllib.request, zlib

YEAR = 2025
# Europe and the Mediterranean: 15°W - 45°E, 35°N - 75°N.
XS = range(34, 46)
YS = range(21, 29)

src = sys.argv[1] if len(sys.argv) > 1 else "build/lp-tiles"
out = os.path.join(os.path.dirname(__file__), "..", "Resources", "Data", "lightpollution")
os.makedirs(src, exist_ok=True)
os.makedirs(out, exist_ok=True)
count = 0
for x in XS:
    for y in YS:
        name = f"binary_tile_{x}_{y}.dat.gz"
        path = os.path.join(src, name)
        if not os.path.exists(path):
            url = f"https://djlorenz.github.io/astronomy/binary_tiles/{YEAR}/{name}"
            urllib.request.urlretrieve(url, path)
        raw = gzip.open(path).read()
        assert len(raw) == 360001, (name, len(raw))
        c = zlib.compressobj(9, zlib.DEFLATED, -15)
        data = c.compress(raw) + c.flush()
        open(os.path.join(out, f"{x}_{y}.deflate"), "wb").write(data)
        count += 1
open(os.path.join(out, "SOURCE.txt"), "w").write(
    f"Light Pollution Atlas {YEAR}, David Lorenz - https://djlorenz.github.io/astronomy/lp/\n"
    "Artificial sky brightness at zenith from VIIRS nighttime lights (Earth Observation Group, Colorado School of Mines).\n"
    "Not the Bortle scale. Tiles x 34-45, y 21-28 (15W-45E, 35N-75N).\n")
print(count, "tiles")
