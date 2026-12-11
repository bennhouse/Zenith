# Fetches DSS2 colour cutouts (CDS hips2fits, alasky.cds.unistra.fr) of the Messier objects and ~40 bright NGC/IC
# objects for the sky view.   python3 scripts/fetch-dso-images.py Resources/Data/dso.json <raw dir>
# then: swift scripts/process-dso-images.swift <raw dir> Resources/Data/dsoimages
import json, sys, time, urllib.request, urllib.parse, os
dso = json.load(open(sys.argv[1])); out = sys.argv[2]
extra = ["NGC 6960","NGC 6992","NGC 1499","NGC 7000","IC 5070","IC 434","B033","NGC 2237","IC 1805","IC 1848",
 "NGC 2024","IC 405","IC 443","C009","C014","NGC 281","NGC 6888","NGC 7635","IC 1396","NGC 7023","NGC 2264",
 "NGC 253","NGC 4565","NGC 891","NGC 4631","NGC 7293","NGC 6543","NGC 2392","NGC 7009","NGC 6946","NGC 5139",
 "NGC 5128","NGC 2174","NGC 457","NGC 1909","IC 5146","NGC 6822","HCG092","NGC 4038","NGC 2261","IC 1396"]
sel = [d for d in dso if d['m']] + [d for d in dso if d['id'] in set(extra) and not d['m']]
man = []
for d in sel:
    maj = d['maj'] or 8
    fov = min(5.0, max(0.15, maj * 1.6 / 60))
    # About 9 arcsec per pixel for the large objects (zoomed in they would look blocky), 512 px at least.
    px = int(min(2048, max(512, -(-fov * 3600 / 9 // 256) * 256)))
    name = d['id'].replace(' ', '_') + '.jpg'
    p = os.path.join(out, name)
    if not os.path.exists(p):
        q = urllib.parse.urlencode(dict(hips='CDS/P/DSS2/color', width=px, height=px, fov=round(fov,4), projection='TAN',
                                        coordsys='icrs', ra=d['ra'], dec=d['dec'], format='jpg'))
        for k in range(4):
            try:
                data = urllib.request.urlopen('https://alasky.cds.unistra.fr/hips-image-services/hips2fits?' + q, timeout=60).read()
                if data[:2] != b'\xff\xd8': raise Exception('not jpeg')
                open(p, 'wb').write(data); break
            except Exception as e:
                print('retry', d['id'], e, file=sys.stderr); time.sleep(3 * (k + 1))
        time.sleep(0.4)
    if os.path.exists(p): man.append(dict(id=d['id'], file=name, fov=round(fov, 4)))
json.dump(man, open(os.path.join(out, 'manifest.json'), 'w'), indent=0)
print(len(sel), len(man))
