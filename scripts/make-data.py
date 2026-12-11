#!/usr/bin/env python3
"""Builds Zenith's sky catalogues (Resources/Data/*.json) from the public sources.

    python3 scripts/make-data.py <hygdata_v41.csv> <OpenNGC NGC.csv> <OpenNGC addendum.csv> <stellarium skycultures/modern/index.json>

Sources (download them first):
  - HYG database v4.1, CC BY-SA 4.0 (astronexus/HYG-Database, hyg/CURRENT/hygdata_v41.csv)
  - OpenNGC, CC BY-SA 4.0 (mattiaverga/OpenNGC, database_files/NGC.csv and addendum.csv)
  - Stellarium "modern" sky culture, constellation lines (Stellarium/stellarium, skycultures/modern/index.json)

Output:
  stars.json           [hip, ra°, dec°, mag, b-v, name] for every star to mag 6.5 plus every star the
                       constellation lines use; J2000.
  dso.json             Messier objects, named objects and NGC/IC brighter than mag 10.
  constellations.json  88 constellations: abbreviation, Italian and Latin name, lines as HIP numbers.
"""
import csv, json, sys, os

hyg, ngc, addendum, cult = sys.argv[1:5]
out = os.path.join(os.path.dirname(__file__), "..", "Resources", "Data")

# --- constellations
IT = {
 "And":"Andromeda","Ant":"Macchina Pneumatica","Aps":"Uccello del Paradiso","Aqr":"Acquario","Aql":"Aquila","Ara":"Altare",
 "Ari":"Ariete","Aur":"Auriga","Boo":"Boote","Cae":"Bulino","Cam":"Giraffa","Cnc":"Cancro","CVn":"Cani da Caccia",
 "CMa":"Cane Maggiore","CMi":"Cane Minore","Cap":"Capricorno","Car":"Carena","Cas":"Cassiopea","Cen":"Centauro","Cep":"Cefeo",
 "Cet":"Balena","Cha":"Camaleonte","Cir":"Compasso","Col":"Colomba","Com":"Chioma di Berenice","CrA":"Corona Australe",
 "CrB":"Corona Boreale","Crv":"Corvo","Crt":"Cratere","Cru":"Croce del Sud","Cyg":"Cigno","Del":"Delfino","Dor":"Dorado",
 "Dra":"Drago","Equ":"Cavallino","Eri":"Eridano","For":"Fornace","Gem":"Gemelli","Gru":"Gru","Her":"Ercole","Hor":"Orologio",
 "Hya":"Idra","Hyi":"Idra Maschio","Ind":"Indiano","Lac":"Lucertola","Leo":"Leone","LMi":"Leone Minore","Lep":"Lepre",
 "Lib":"Bilancia","Lup":"Lupo","Lyn":"Lince","Lyr":"Lira","Men":"Mensa","Mic":"Microscopio","Mon":"Unicorno","Mus":"Mosca",
 "Nor":"Regolo","Oct":"Ottante","Oph":"Ofiuco","Ori":"Orione","Pav":"Pavone","Peg":"Pegaso","Per":"Perseo","Phe":"Fenice",
 "Pic":"Pittore","Psc":"Pesci","PsA":"Pesce Australe","Pup":"Poppa","Pyx":"Bussola","Ret":"Reticolo","Sge":"Freccia",
 "Sgr":"Sagittario","Sco":"Scorpione","Scl":"Scultore","Sct":"Scudo","Ser":"Serpente","Sex":"Sestante","Tau":"Toro",
 "Tel":"Telescopio","Tri":"Triangolo","TrA":"Triangolo Australe","Tuc":"Tucano","UMa":"Orsa Maggiore","UMi":"Orsa Minore",
 "Vel":"Vele","Vir":"Vergine","Vol":"Pesce Volante","Vul":"Volpetta",
}
c = json.load(open(cult, encoding="utf-8"))
cons, used = [], set()
for k in c["constellations"]:
    ab = k["id"].split()[-1]
    lines = k["lines"]
    for seg in lines:
        for h in seg:
            if isinstance(h, int): used.add(h)
    cons.append({"abbr": ab, "it": IT[ab], "latin": k["common_name"].get("native", ""),
                 "lines": [[h for h in seg if isinstance(h, int)] for seg in lines]})
assert len(cons) == 88, len(cons)

# --- stars
# Italian spellings of the proper names that differ from the IAU ones.
STAR_IT = {"Polaris": "Stella Polare", "Pollux": "Polluce", "Castor": "Castore", "Regulus": "Regolo",
           "Procyon": "Procione", "Spica": "Spica", "Fomalhaut": "Fomalhaut"}
stars, have = [], set()
for r in csv.DictReader(open(hyg, encoding="utf-8")):
    if r["proper"] == "Sol" or not r["mag"]:
        continue
    hip = int(r["hip"]) if r["hip"] else 0
    mag = float(r["mag"])
    if mag > 6.5 and hip not in used:
        continue
    name = STAR_IT.get(r["proper"], r["proper"])
    bayer = (r["bayer"] + " " + r["con"]).strip() if r["bayer"] else ""
    bv = float(r["ci"]) if r["ci"] else 0.6
    stars.append([hip, round(float(r["ra"]) * 15, 5), round(float(r["dec"]), 5), round(mag, 2), round(bv, 2), name, bayer, r["con"]])
    if hip: have.add(hip)
missing = used - have
assert not missing, f"constellation stars missing from HYG: {sorted(missing)[:20]}"
stars.sort(key=lambda s: s[3])

# --- deep sky
IT_DSO = {
 "M1":"Nebulosa Granchio","M8":"Nebulosa Laguna","M13":"Grande Ammasso di Ercole","M16":"Nebulosa Aquila","M17":"Nebulosa Omega",
 "M20":"Nebulosa Trifida","M27":"Nebulosa Manubrio","M31":"Galassia di Andromeda","M32":"Satellite di Andromeda","M110":"Satellite di Andromeda",
 "M33":"Galassia del Triangolo","M42":"Grande Nebulosa di Orione","M43":"Nebulosa di De Mairan","M44":"Presepe","M45":"Pleiadi",
 "M51":"Galassia Vortice","M57":"Nebulosa Anello","M63":"Galassia Girasole","M64":"Galassia Occhio Nero","M76":"Piccola Nebulosa Manubrio",
 "M81":"Galassia di Bode","M82":"Galassia Sigaro","M83":"Galassia Girandola del Sud","M97":"Nebulosa Civetta","M101":"Galassia Girandola",
 "M104":"Galassia Sombrero","M24":"Nube Stellare del Sagittario","M7":"Ammasso di Tolomeo","M6":"Ammasso Farfalla","M11":"Ammasso Anitra Selvatica",
 "M4":"Ammasso di Antares","M22":"Grande Ammasso del Sagittario","M3":"Ammasso dei Cani da Caccia","M92":"Ammasso di Ercole minore",
 "M78":"Nebulosa di Orione nord","M35":"Ammasso dei Gemelli","M41":"Ammasso del Cane Maggiore","M5":"Ammasso del Serpente",
 "NGC7000":"Nebulosa Nord America","IC5070":"Nebulosa Pellicano","NGC869":"Doppio Ammasso di Perseo (h)","NGC884":"Doppio Ammasso di Perseo (χ)",
 "IC434":"Nebulosa Testa di Cavallo","NGC2024":"Nebulosa Fiamma","NGC6960":"Velo occidentale","NGC6992":"Velo orientale","NGC6995":"Velo orientale",
 "NGC2237":"Nebulosa Rosetta","NGC2244":"Ammasso della Rosetta","IC1396":"Nebulosa Proboscide d'Elefante","NGC253":"Galassia dello Scultore",
 "NGC5139":"Omega Centauri","NGC104":"47 Tucanae","NGC7293":"Nebulosa Elica","IC1805":"Nebulosa Cuore","IC1848":"Nebulosa Anima",
 "NGC6888":"Nebulosa Crescente","IC405":"Nebulosa Stella Fiammeggiante","NGC1499":"Nebulosa California","NGC2392":"Nebulosa Eschimese",
 "NGC3372":"Nebulosa della Carena","NGC7635":"Nebulosa Bolla","NGC281":"Nebulosa Pac-Man","IC2118":"Nebulosa Testa di Strega",
 "NGC4565":"Galassia Ago","NGC891":"Galassia di Andromeda di taglio","NGC2264":"Ammasso Albero di Natale","NGC457":"Ammasso Civetta",
 "NGC6543":"Nebulosa Occhio di Gatto","NGC7662":"Nebulosa Palla di Neve Blu","NGC1977":"Nebulosa Uomo che Corre","IC59":"Nebulosa Gamma Cas",
 "NGC6823":"Ammasso della Volpetta","Mel020":"Ammasso di Alfa Persei","Mel111":"Ammasso della Chioma","C 041":"Iadi",
}
TYPES = {"**":"double","G":"galaxy","GPair":"galaxy","GTrpl":"galaxy","GGroup":"galaxy","OCl":"open","GCl":"globular","PN":"planetary",
         "HII":"nebula","EmN":"nebula","Neb":"nebula","RfN":"nebula","SNR":"snr","Cl+N":"nebula","*Ass":"open","DrkN":"dark","Other":"other"}

def deg(s, hours):
    sign = -1 if s.startswith("-") else 1
    p = [float(x) for x in s.lstrip("+-").split(":")]
    v = p[0] + p[1] / 60 + p[2] / 3600
    return sign * v * (15 if hours else 1)

def num(s):
    try: return float(s)
    except ValueError: return None

dsos, seenM = [], set()
for f in (ngc, addendum):
    for r in csv.DictReader(open(f, encoding="utf-8"), delimiter=";"):
        t = r["Type"]
        name = r["Name"]
        m = r["M"]
        # M102: OpenNGC lists it as a duplicate of M101; Zenith follows the common identification with NGC 5866.
        if name == "NGC5866": m = "102"
        if (t in ("Dup", "NonEx", "*", "**", "Nova") and not (m and t == "**")) or not r["RA"]:
            continue
        mag = num(r["V-Mag"]) or num(r["B-Mag"])
        mid = f"M{int(m)}" if m else None
        key = name.replace("NGC0", "NGC").replace("NGC0", "NGC").replace("IC0", "IC").replace("IC0", "IC")
        while key.startswith(("NGC0", "IC0")):
            key = key.replace("NGC0", "NGC").replace("IC0", "IC")
        common = r["Common names"]
        it = IT_DSO.get(mid or "", IT_DSO.get(key, ""))
        if not (mid or common or it or (mag is not None and mag <= 10.0)):
            continue
        if mid: seenM.add(int(m))
        if key.startswith("NGC"): label = "NGC " + key[3:]
        elif key.startswith("IC"): label = "IC " + key[2:]
        else: label = key
        dsos.append({"id": mid or label, "m": int(m) if m else None, "ngc": label, "type": TYPES.get(t, "other"),
                     "ra": round(deg(r["RA"], True), 4), "dec": round(deg(r["Dec"], False), 4),
                     "maj": num(r["MajAx"]), "min": num(r["MinAx"]), "pa": num(r["PosAng"]), "mag": mag,
                     "con": r["Const"], "it": it, "en": common.split(",")[0] if common else ""})
assert seenM == set(range(1, 111)), sorted(set(range(1, 111)) - seenM)

json.dump(stars, open(os.path.join(out, "stars.json"), "w"), ensure_ascii=False, separators=(",", ":"))
json.dump(dsos, open(os.path.join(out, "dso.json"), "w"), ensure_ascii=False, separators=(",", ":"))
json.dump(cons, open(os.path.join(out, "constellations.json"), "w"), ensure_ascii=False, separators=(",", ":"))
print(f"{len(stars)} stars, {len(dsos)} deep-sky objects, {len(cons)} constellations")
