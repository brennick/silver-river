#!/usr/bin/python3
"""Install Silver River as a macOS wallpaper and lock screen.

  python3 install.py <video.mov> [more.mov]   install, saving your current wallpaper settings first; the first video is selected
  python3 install.py --restore                remove it and put those settings back
"""
import json, os, sys, shutil, plistlib, subprocess, datetime, pathlib, time
HERE = pathlib.Path(__file__).resolve().parent
W = pathlib.Path.home() / "Library/Application Support/com.apple.wallpaper"
MAN, IDX, BK = W/"aerials/manifest/entries.json", W/"Store/Index.plist", HERE/"backup"
CAT, SUB = "7D0A5B1E-51F3-4B0C-8E27-3C6A90D4E2C1", "7D0A5B1E-51F3-4B0C-8E27-3C6A90D4E2B1"
PLAIN = ("7D0A5B1E-51F3-4B0C-8E27-3C6A90D4E2A1", "Silver River", "SILVER_RIVER", "thumbnail.png")
LINES = ("7D0A5B1E-51F3-4B0C-8E27-3C6A90D4E2A2", "Silver River Constellations", "SILVER_RIVER_LINES", "thumbnail-constellations.png")
IDS = (PLAIN[0], LINES[0])
video = lambda i: W/f"aerials/videos/{i}.mov"
thumb = lambda i: W/f"aerials/thumbnails/{i}.png"

def write(path, data):
    tmp = path.with_name(path.name + ".tmp"); tmp.write_bytes(data); os.replace(tmp, path)
def strip(d):
    d["assets"] = [a for a in d["assets"] if a["id"] not in IDS]; d["categories"] = [c for c in d["categories"] if c["id"] != CAT]; return d
def restart():
    subprocess.run(["killall", "WallpaperAgent"], check=False); time.sleep(3)

if len(sys.argv) < 2: sys.exit(__doc__)
if sys.argv[1] == "--restore":
    if not (BK/"Index.plist").exists(): sys.exit("No backup found. Pick another wallpaper in System Settings instead.")
    write(MAN, json.dumps(strip(json.loads(MAN.read_text()))).encode())
    write(IDX, (BK/"Index.plist").read_bytes())
    for i in IDS: video(i).unlink(missing_ok=True); thumb(i).unlink(missing_ok=True)
    restart(); print("restored"); sys.exit()

todo = [(pathlib.Path(a), LINES if "constellations" in pathlib.Path(a).name else PLAIN) for a in sys.argv[1:]]
for f, _ in todo:
    if not f.is_file(): sys.exit(f"No such file: {f}")
if not (BK/"Index.plist").exists():
    BK.mkdir(exist_ok=True); shutil.copy2(IDX, BK/"Index.plist"); shutil.copy2(MAN, BK/"entries.json")
d = json.loads(MAN.read_text()); have = {a["id"]: a for a in d["assets"] if a["id"] in IDS and video(a["id"]).exists()}; strip(d)
for f, (i, name, shot, png) in todo:
    tmp = video(i).with_suffix(".part"); subprocess.run(["cp", "-c", str(f), str(tmp)], check=True); os.chmod(tmp, 0o600); os.replace(tmp, video(i)); shutil.copyfile(HERE/png, thumb(i))
    have[i] = {"accessibilityLabel": name, "categories": [CAT], "id": i, "includeInShuffle": False, "localizedNameKey": name, "pointsOfInterest": {}, "preferredOrder": IDS.index(i),
        "previewImage": thumb(i).as_uri(), "shotID": shot, "showInTopLevel": True, "subcategories": [SUB], "url-4K-SDR-240FPS": video(i).as_uri()}
d["assets"] += [have[i] for i in IDS if i in have]; first = todo[0][1][0]; img = thumb(first).as_uri()
sub = {"id": SUB, "localizedDescriptionKey": "Silver River", "localizedNameKey": "Silver River", "preferredOrder": 0, "previewImage": img, "representativeAssetID": first}
d["categories"].append({"id": CAT, "localizedDescriptionKey": "Silver River", "localizedNameKey": "Silver River", "preferredOrder": 7, "previewImage": img, "representativeAssetID": first, "subcategories": [sub]})
write(MAN, json.dumps(d).encode())
p = plistlib.loads(IDX.read_bytes()); now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None, microsecond=0)
content = {"Choices": [{"Configuration": plistlib.dumps({"assetID": first}, fmt=plistlib.FMT_BINARY), "Files": [], "Provider": "com.apple.wallpaper.choice.aerials"}], "EncodedOptionValues": "$null", "Shuffle": "$null"}
for k in ("AllSpacesAndDisplays", "SystemDefault"):
    p[k] = {"Linked": {"Content": content, "LastSet": now, "LastUse": now}, "Type": "linked"}
write(IDX, plistlib.dumps(p, fmt=plistlib.FMT_BINARY)); restart(); print("installed", ", ".join(v[1] for _, v in todo))
