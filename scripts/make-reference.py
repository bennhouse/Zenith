#!/usr/bin/env python3
"""Moonrise/moonset are for the upper limb (mean radius 0.26°).
Reference values for `zenith-cli selftest`, from Skyfield + JPL DE421 (independent of Zenith's code).
    pip install skyfield && python3 scripts/make-reference.py > Tests/Fixtures/reference.json
Skyfield downloads de421.bsp (16 MB) into the current folder if missing; a copy is in _backups/Zenith-de421.bsp."""
import json
from skyfield.api import load, wgs84, Star
from skyfield import almanac
ts = load.timescale(); eph = load('de421.bsp')
earth = eph['earth']
sites = {"Milano": (45.4642, 9.19, 120), "Campo Imperatore": (42.4425, 13.5586, 2130), "Lampedusa": (35.50, 12.60, 20)}
bodies = {"sun": eph['sun'], "moon": eph['moon'], "venus": eph['venus'], "mars": eph['mars'],
          "jupiter": eph['jupiter barycenter'], "saturn": eph['saturn barycenter']}
stars = {"vega": Star(ra_hours=18.61565, dec_degrees=38.78369), "m31": Star(ra_hours=10.6848/15, dec_degrees=41.2691),
         "polaris": Star(ra_hours=2.52975, dec_degrees=89.26411)}
times = [(2026,12,11,21,30), (2027,6,21,1,0), (2027,3,15,18,45), (2026,12,12,6,10)]
out = {"positions": [], "events": [], "phases": []}
for name,(lat,lon,el) in sites.items():
    loc = wgs84.latlon(lat, lon, el); obs = earth + loc
    for tt in times:
        t = ts.utc(*tt)
        row = {"site": name, "lat": lat, "lon": lon, "elev": el, "utc": t.utc_iso(), "objects": {}}
        for b, body in {**bodies, **stars}.items():
            alt, az, d = obs.at(t).observe(body).apparent().altaz()
            row["objects"][b] = [round(alt.degrees, 4), round(az.degrees, 4)]
        row["moonIllum"] = round(float(almanac.fraction_illuminated(eph, 'moon', t)), 4)
        out["positions"].append(row)
    for day in [(2026,12,11), (2027,6,21), (2027,3,15)]:
        t0 = ts.utc(day[0], day[1], day[2], 11 - 0); t1 = ts.utc(day[0], day[1], day[2] + 1, 11)
        ev = {"site": name, "lat": lat, "lon": lon, "elev": el, "from": t0.utc_iso(), "to": t1.utc_iso(), "list": []}
        for label, f in [("sunrise", almanac.sunrise_sunset(eph, loc))]:
            tt_, yy = almanac.find_discrete(t0, t1, f)
            for a, b in zip(tt_, yy): ev["list"].append(["sunrise" if b else "sunset", a.utc_iso()])
        tt_, yy = almanac.find_discrete(t0, t1, almanac.dark_twilight_day(eph, loc))
        names = {0: "night", 1: "astro", 2: "nautical", 3: "civil", 4: "day"}
        prev = almanac.dark_twilight_day(eph, loc)(t0)
        for a, b in zip(tt_, yy):
            ev["list"].append([f"twilight {names[int(prev)]}->{names[int(b)]}", a.utc_iso()]); prev = b
        tt_, yy = almanac.find_discrete(t0, t1, almanac.risings_and_settings(eph, eph['moon'], loc, radius_degrees=0.26))
        for a, b in zip(tt_, yy): ev["list"].append(["moonrise" if b else "moonset", a.utc_iso()])
        out["events"].append(ev)
tt_, yy = almanac.find_discrete(ts.utc(2026,12,1), ts.utc(2027,3,1), almanac.moon_phases(eph))
out["phases"] = [[int(y), t.utc_iso()] for t, y in zip(tt_, yy)]
print(json.dumps(out, indent=1))
