#!/usr/bin/python3
"""Download the sky surveys that measured/ is worked out from, into data/ (about 6.5 GB, and safe to delete afterwards).

  python3 measure/fetch.py              everything that is missing
  python3 measure/fetch.py maps stars   only some of: maps stars gas clouds

maps   NASA Deep Star Maps 2020: the Milky Way as seen by Gaia
stars  Gaia DR3 (positions, colours, distances) and the HYG catalogue (the brightest stars, with names)
gas    glowing hydrogen and oxygen: the Northern Sky Narrowband Survey, and SHASSA for the southern sky
clouds the blue and gold dust around Antares and the Pleiades, and the Andromeda galaxy, from the Digitized Sky Survey
"""
import concurrent.futures as cf, json, math, os, pathlib, subprocess, sys, time, urllib.parse, urllib.request
D = pathlib.Path(__file__).resolve().parent.parent / "data"
NASA = "https://assets.science.nasa.gov/content/dam/science/cds/svs/a000000/a004800/a004851/"
HYG = "https://raw.githubusercontent.com/astronexus/HYG-Database/main/hyg/CURRENT/hygdata_v41.csv"
TAP = "https://gea.esac.esa.int/tap-server/tap/sync"
CUT = "https://alasky.cds.unistra.fr/hips-image-services/hips2fits"
MAG, CAP = 11.9, 50000

def get(url, data=None, tries=9, timeout=170):
    for n in range(tries):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, data=data, headers={"User-Agent": "Mozilla/5.0 (compatible; python-urllib)"}), timeout=timeout) as r: return r.read()
        except Exception as e:
            if n == tries - 1: raise
            time.sleep(min(60, 2 * 2 ** n))
def save(path, blob):
    path.parent.mkdir(parents=True, exist_ok=True); t = path.with_name(path.name + ".part"); t.write_bytes(blob); os.replace(t, path)

def maps():
    p = D/"milkyway"/"milkyway_2020_64k_gal.exr"
    if p.exists(): return
    p.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["curl", "-fL", "--retry", "5", "-C", "-", "-o", str(p) + ".part", NASA + p.name], check=True); os.replace(str(p) + ".part", p)

def patch(level, i):  # Gaia numbers its stars by sky position, so a range of ids is a patch of sky
    size = 34359738368 * 4 ** (12 - level)
    q = f"SELECT ra,dec,parallax,parallax_error,phot_g_mean_mag,bp_rp FROM gaiadr3.gaia_source WHERE phot_g_mean_mag<{MAG} AND source_id>={i*size} AND source_id<{(i+1)*size}"
    rows = get(TAP, urllib.parse.urlencode({"REQUEST": "doQuery", "LANG": "ADQL", "FORMAT": "csv", "QUERY": q}).encode()).decode().splitlines()[1:]
    if len(rows) >= 2000 and len(rows) % 1000 == 0:  # hit the server's row limit: ask for four smaller patches
        rows = [r for k in range(4) for r in patch(level + 1, 4 * i + k)]
    return rows
def stars():
    p = D/"hyg"/"hygdata_v41.csv"
    if not p.exists(): save(p, get(HYG))
    parts = D/"gaia"/"parts"; parts.mkdir(parents=True, exist_ok=True); n = 192
    def one(i):
        f = parts/f"{i:03d}.csv"
        if not f.exists(): save(f, ("\n".join(patch(2, i)) + "\n").encode())
    with cf.ThreadPoolExecutor(5) as ex:
        for k, _ in enumerate(ex.map(one, range(n)), 1):
            if k % 24 == 0: print(f"stars: {k}/{n} patches", flush=True)

def icrs(l, b):  # galactic to equatorial, degrees
    l, b, A, d, L = (math.radians(x) for x in (l, b, 192.85948, 27.12825, 122.93192))
    s = math.sin(b)*math.sin(d) + math.cos(b)*math.cos(d)*math.cos(L - l)
    a = A + math.atan2(math.cos(b)*math.sin(L - l), math.sin(b)*math.cos(d) - math.cos(b)*math.sin(d)*math.cos(L - l))
    return math.degrees(a) % 360, math.degrees(math.asin(s))
NL, NB, TW, TH, PX = 32, 8, 1024, 1024, 360 / 32768   # 32 x 8 tiles of 1024 pixels: |b| < 45 degrees at 40 arcseconds
def gas():
    def one(a):
        name, hips, i, j = a; f = D/name/f"{i:02d}_{j}.fits"
        if f.exists(): return
        l0, b0 = 180 - (i + 0.5) * TW * PX, (j + 0.5 - NB / 2) * TH * PX
        box = [icrs(l0 + x * TW * PX / 2, b0 + y * TH * PX / 2)[1] for x in (-1, 0, 1) for y in (-1, 0, 1)]
        if name in ("nsns", "oiii") and max(box) < -28 or name == "shassa" and min(box) > 12: return   # not covered
        ra, dec = icrs(0, 0)
        w = {"NAXIS": 2, "NAXIS1": TW, "NAXIS2": TH, "CTYPE1": "GLON-CAR", "CTYPE2": "GLAT-CAR", "CRVAL1": 0.0, "CRVAL2": 0.0, "CDELT1": -PX, "CDELT2": PX,
             "CRPIX1": l0 / PX + TW / 2 + 0.5, "CRPIX2": -b0 / PX + TH / 2 + 0.5, "CUNIT1": "deg", "CUNIT2": "deg"}
        blob = get(CUT + "?" + urllib.parse.urlencode({"hips": hips, "wcs": json.dumps(w), "format": "fits"}))
        if blob[:6] != b"SIMPLE": raise RuntimeError(blob[:200])
        save(f, blob)
    jobs = [(n, h, i, j) for n, h in (("nsns", "simg.de/P/NSNS/DR0_2/halpha"), ("shassa", "CDS/P/SHASSA/FL"), ("finkbeiner", "CDS/P/Finkbeiner"), ("oiii", "simg.de/P/NSNS/DR0_2/oiii")) for i in range(NL) for j in range(NB)]
    with cf.ThreadPoolExecutor(8) as ex:
        for k, _ in enumerate(ex.map(one, jobs), 1):
            if k % 64 == 0: print(f"gas: {k}/{len(jobs)} tiles", flush=True)

# Dust lit by nearby stars, from the Digitized Sky Survey: name, l and b of the centre, width and height in tiles of 256 pixels (2.8 degrees)
CLOUDS = [("antares", 353.0, 17.0, 5, 5), ("pleiades", 166.55, -23.5, 2, 2), ("andromeda", 121.17, -21.57, 2, 2)]
def clouds():
    def one(a):
        name, l, b, w, h, x, y = a; f = D/"clouds"/f"{name}_{x}_{y}.fits"
        if f.exists(): return
        cx, cy = round((180 - ((l + 180) % 360 - 180)) / PX - w * 128) + x * 256, round((b + 45) / PX - h * 128) + y * 256
        wcs = {"NAXIS": 2, "NAXIS1": 256, "NAXIS2": 256, "CTYPE1": "GLON-CAR", "CTYPE2": "GLAT-CAR", "CRVAL1": 0.0, "CRVAL2": 0.0, "CDELT1": -PX, "CDELT2": PX, "CRPIX1": 16384.5 - cx, "CRPIX2": 4096.5 - cy, "CUNIT1": "deg", "CUNIT2": "deg"}
        blob = get(CUT + "?" + urllib.parse.urlencode({"hips": "CDS/P/DSS2/color", "wcs": json.dumps(wcs), "format": "fits"}))
        if blob[:6] != b"SIMPLE": raise RuntimeError(blob[:200])
        save(f, blob)
    with cf.ThreadPoolExecutor(6) as ex: list(ex.map(one, [(n, l, b, w, h, x, y) for n, l, b, w, h in CLOUDS for x in range(w) for y in range(h)]))

if __name__ == "__main__":
    todo = sys.argv[1:] or ["maps", "stars", "gas", "clouds"]
    if set(todo) - {"maps", "stars", "gas", "clouds"}: sys.exit(__doc__)
    for t in todo: globals()[t](); print(t, "done", flush=True)
