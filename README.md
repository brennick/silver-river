# Silver River

An animated wallpaper for macOS that takes you once around the Milky Way. It's built from real sky surveys: the stars, their colours, the dust and the nebulae are where they are in the sky. It moves on the lock screen, settles to a still on the desktop, and loops without a visible seam.

"Silver River" is the old Chinese name for the Milky Way.

VIDEO_LINK

## What you'll see

The camera starts at the centre of the galaxy and turns through a full circle in four minutes.

| Time | View |
| --- | --- |
| 0:00 | The centre of the galaxy, with Scorpius and orange Antares |
| 0:35 | The Aquila Rift, a dark cloud that splits the Milky Way, and Altair |
| 1:00 | Cygnus: Deneb, the North America Nebula and the Veil |
| 1:25 | Cassiopeia, with the Andromeda galaxy below |
| 1:55 | The Pleiades, Taurus and the California Nebula |
| 2:20 | Orion inside Barnard's Loop |
| 2:35 | Sirius, the brightest star in the sky |
| 3:00 | The Gum Nebula, a giant bubble left by old supernovas |
| 3:15 | The Carina Nebula |
| 3:25 | The Southern Cross, the Coalsack and Alpha Centauri |
| 4:00 | Back to the centre of the galaxy |

| | |
| --- | --- |
| ![The centre of the galaxy](images/centre.jpg) | ![Cygnus, with the North America Nebula](images/cygnus.jpg) |
| ![Orion inside Barnard's Loop](images/orion.jpg) | ![The Southern Cross and the Carina Nebula](images/southern-cross.jpg) |

There's also a version with faint lines that fade in as each constellation passes:

![Orion with constellation lines](images/orion-constellations.jpg)

## Videos

| Version | Resolution | Frame rate | Length | How to get it |
| --- | --- | --- | --- | --- |
| Short | 2560 × 1440 | 60 fps | 12 s excerpt, jumps when it repeats | [`video/silver-river-preview-1440p.mov`](video/silver-river-preview-1440p.mov) |
| Full | 4096 × 2304 | 240 fps | 4 min, seamless loop | Too large for the repo, so generate it with the steps below |
| Constellations | 4096 × 2304 | 240 fps | 4 min, seamless loop | The same, with faint lines joining the constellations |

All are 10-bit HEVC in Display P3.

## Generate the full version

You need an Apple silicon Mac, the Xcode Command Line Tools (`xcode-select --install`), and about 13 GB of free space.

```bash
./build.sh
```

```bash
./render.sh full
```

This writes `silver-river-4k-240fps.mov` (about SIZE_GB GB). For the version with lines, use `./render.sh constellations`.

The first run downloads about 6.5 GB of sky data, which takes around half an hour. If a download fails, run the same command again and it carries on from there. After that, each version takes about RENDER_MIN minutes on an M5 Pro. When it's done you can delete the `data` and `build` folders.

By default it runs at about 80% so the laptop stays cooler. To go faster, use `DUTY=1 ./render.sh full`.

Other outputs:

```bash
./render.sh preview   # 12 s at 1440p
./render.sh still     # one 5K PNG
```

To change the route, edit `path.txt`. Each line is a galactic longitude, then the latitude, field of view, exposure and time to spend there. The look is set by options on `./silver`, such as `--gas` (nebula brightness), `--map` (Milky Way brightness), `--glow` (halos on bright stars), `--soften` (how sharp the faintest stars are) and `--lift` (how far the constellation stars stand out).

## Install as your wallpaper

```bash
python3 install.py silver-river-4k-240fps.mov
```

To undo it and restore your previous wallpaper:

```bash
python3 install.py --restore
```

You can install both versions at once by naming both files. The first one is selected and the other is in System Settings > Wallpaper.

macOS has no official way to add your own video wallpaper. The installer adds an entry to the list of video wallpapers in `~/Library/Application Support/com.apple.wallpaper`, selects it, and restarts the wallpaper process. It saves your current settings to `backup/` first. A macOS update may remove the entry; run the installer again if so.

Tested only on macOS 27.0 with Apple silicon.

## How it works

| File | Role |
| --- | --- |
| `fetch.py` | Downloads the sky data. |
| `prep.cpp` | Turns it into three layers: the Milky Way, 2.8 million individual stars, and glowing gas. |
| `space.metal` | Draws each frame: the layers, the shape and halo of each star, and the final colour. |
| `main.swift` | Flies the camera and encodes the video. |
| `path.txt` | The camera's route. |
| `figures.txt` | Which stars each constellation line joins. |
| `trim.swift` | Cuts off a 5 second lead-in, because the encoder's first frames are soft. |
| `marks.py` | Marks the frames where macOS may start using the higher layers. |
| `install.py` | Installs or removes the wallpaper. |

**What's real and what isn't.** Positions, colours, relative brightness, dust and gas are measured. As in most astronomy photos, faint light is brightened so you can see it, and the bright stars are lifted so the constellations stand out. Nearby stars also drift slightly against the far ones, as if the camera were moving on a circle 16 light years wide, to give some depth. Beyond 400 light years they don't move, so clusters stay inside their nebulae.

**Repairs to the data.** The map draws stars without a measured colour as white, which turns the dustiest lanes grey, so the colour of the sky around them is carried in. The faintest stars are also toned down, because at this size they look like film grain. The southern hydrogen survey has streaks from bright stars. Those spots are replaced from a second, star-free map, and the leftovers around the 45 brightest southern stars are cleaned up.

**No flicker.** The faintest stars are narrower than a pixel, so they blinked on and off as they moved. Drawing them slightly wider cut the change in a star's light between frames from 41% to 5%. The halos of bright stars also grow in as they enter the frame, instead of flashing on at the edge.

**The loop.** The camera turns exactly 360° around the galaxy, and its speed and tilt come from curves that wrap around, so the last frame leads straight into the first.

**Smooth unlock.** When you unlock your Mac, macOS stretches the last 1.8 seconds of video over 5 seconds. That needs 240 fps, HEVC temporal layers and marks showing where it can switch between them. The [Ember Sea](https://github.com/brennick/ember-sea) README explains this in detail.

## Data and credits

| Source | Used for |
| --- | --- |
| [NASA Deep Star Maps 2020](https://svs.gsfc.nasa.gov/4851) (NASA/Goddard Space Flight Center Scientific Visualization Studio; Gaia DR2: ESA/Gaia/DPAC) | The Milky Way and its dust |
| [Gaia DR3](https://www.cosmos.esa.int/gaia) (ESA/Gaia/DPAC) | Positions, colours and distances of the stars |
| [HYG database](https://github.com/astronexus/HYG-Database) (David Nash, CC BY-SA 4.0) | The brightest stars and their names |
| [Northern Sky Narrowband Survey](http://www.simg.de/nebulae3/dr0_2) (Stefan Ziegenbalg, CC BY-NC-SA 4.0) | Glowing hydrogen and oxygen in the northern sky |
| [SHASSA](http://amundsen.swarthmore.edu/) (Southern H-Alpha Sky Survey Atlas, Gaustad et al. 2001, supported by the National Science Foundation) | Glowing hydrogen in the southern sky |
| [Finkbeiner 2003](https://ui.adsabs.harvard.edu/abs/2003ApJS..146..407F) (from WHAM, VTSS and SHASSA) | Brightness calibration of the hydrogen |
| [Digitized Sky Survey](https://archive.stsci.edu/dss/copyright.html) (STScI/NASA, coloured by CDS) | Dust around Antares and the Pleiades, and the Andromeda galaxy |

The image cutouts were made with [hips2fits](https://alasky.cds.unistra.fr/hips-image-services/hips2fits), a service of CDS, Strasbourg.

## License

The code is [MIT](LICENSE). The videos and stills are [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/), because the nebula survey they're made from requires it: you can share and adapt them with credit, but not commercially.
