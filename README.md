# ingest.ff

A macOS menu-bar app for getting footage off memory cards and keeping drives tidy. Built for real shoot days with Sony FX3/FX6, DJI and a Zoom F6, but it works with any camera that writes `DCIM`, `M4ROOT`/`PRIVATE/M4ROOT` or `XDROOT`.

**Nothing is ever deleted from a card unless you explicitly press "Clear card …" – and even then it goes to the card's Trash.**

![CC page](docs/cc-interview.png)

## Pages

| Page | What it does |
|---|---|
| **Ingest** | Reads a card, detects the camera, groups clips by day and checks what is already on your Mac or external drives. Copies only new files into `~/Movies/Footage/00_Inbox/<date>_<place>_<topic>_<camera>`, verifies them, tags them in Finder. Place/topic/destination can be set before the card goes in. Optional ProRes proxy generation. |
| **Compact** | Finds duplicate folders and space hogs across drives. |
| **Mirror** | Mirrors a drive to a backup drive (new, changed, moved files). |
| **CC** | Automatic shoot-day ingest straight into a project folder – see below. |

Choose the page the window opens with in **Settings** (⌘,).

## CC page

Press Start, insert cards – copying starts immediately, several cards run in parallel, cards are ejected when verified. A calm green panel tells you when the next card can go in.

| Mode | Video | Audio (Zoom F6 etc.) |
|---|---|---|
| **Interview** | biggest clip of each card → `02_Footage/01_Footage/<Title>_Cam/` (prefixed `FX3_` / `FX6_`); the other clips → `02_Footage/02_B-Roll/<NN>_<Camera>_<Title>/` | biggest take → `03_Audio/01_Interview/<Title>_Zoom/` (mono tracks in `Mono/`); other takes → `03_Audio/03_SFX/<NN>_Zoom_<Title>/` |
| **Footage** | `02_Footage/01_Footage/<NN>_<Camera>[_<Title>]/` | `03_Audio/01_Interview/<NN>_Zoom[_<Title>]/` |
| **B-Roll** | `02_Footage/02_B-Roll/<NN>_<Camera>[_<Title>]/` | `03_Audio/03_SFX/<NN>_Zoom[_<Title>]/` |

- **Presets** (Settings → Presets): cameras and recorders per event type. Each camera has a name (used for folders and `FX3_` prefixes), type (video/audio), card label and *detect by* tokens – model names as the camera reports them (`FX3`, `ILCE-7SM3`) and/or extensions (`.mxf`). In Interview mode every camera of the active preset is one slot. The standard preset is FX3 + FX6 + Zoom F6.
- **Numbers:** one number = one topic across Footage, B-Roll and audio. All cards of one run share the number; a new run gets the next free one. *Link to existing …* reuses a number. A second card of the same camera in one run becomes `FX3-B`.
- **New project** creates a project folder from your template folder (Settings → *New project template*, copied as a whole) or from the built-in structure (`01_Projects`, `02_Footage/01_Footage`, `02_Footage/02_B-Roll`, `03_Audio/01_Interview`, `03_Audio/03_SFX`, `05_Proxies`, `06_Exports` …).
- **Cards** strip shows what is connected and its state; **In project** lists what has already been copied, per number.
- **Anti-duplicate check** (Options): before copying, clips are matched (name + size) against the whole project. If some already exist elsewhere you choose: *Copy new clips only*, *Copy everything anyway* or *Skip card*. Turned off, everything is copied.
- **Proxies** (Options): *From camera* (Sony `SUB` proxies, default) into a subfolder next to the footage, *Generate* ProRes 422 Proxy (720p, all audio tracks, timecode) in the background – needs [ffmpeg](https://ffmpeg.org) (`brew install ffmpeg`) – or *Off*. Folder name is configurable.
- Copies go through `.part` files and are size-verified; re-inserting a half-copied card copies the rest.

Missing project folders are created with the names above; existing ones are found by keyword ("Footage", "B-Roll", "Audio", "Interview", "SFX").

![Duplicate decision](docs/cc-duplicates.png)

## Build

macOS 14+, Xcode command line tools (Swift 5.9+).

```bash
./build.sh            # → build/ingest.ff.app
./build.sh --install  # also copies it to ~/Applications
```

To install somewhere else, put the folder path in a local `.install-dir` file (ignored by git). The app is ad-hoc signed – on first launch right-click → *Open*.

## Updates

From 0.7 on the app checks GitHub Releases for a newer version (once at launch, asking whether to install; switch off in Settings → Updates). *Update to …* in the header downloads the release zip, verifies it is ingest.ff, replaces the app and relaunches. This is the app's only network access (`api.github.com` and the release download).

Publishing a release: `./release.sh 0.8 "What's new"` (sets the version, builds, zips, tags and creates the GitHub release).

## Command line

```bash
Ingest --cc <project> <title> [--footage|--broll] [--nr=<n>] [--proxies|--render-proxies] [--anti-dup [--only-new]] <card> …
Ingest --new-project <name> <parent folder>
Ingest --mirror <source> <backup>
Ingest --analyze <folder> …
Ingest --snapshot <file.png> [cc] [broll|swap|dup] [dark]
```

## License

MIT – see [LICENSE](LICENSE).
