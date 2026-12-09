<p align="center"><img src="docs/icon.png" width="128" alt="MuseListens icon"></p>

# MuseListens

**English** | [日本語](README.ja.md) · [Website](https://reinforce-lab.github.io/MuseListens/)

A macOS menu bar app that turns the sound of your room into a **lifelog your personal AI agent can read** —
without ever storing audio.

Every second, MuseListens classifies what it hears into four coarse classes —
**voice**, **impact** (bumps, knocks, things set down), **mechanical** (grinders, vacuums, appliances), and **other** —
and records *how loud each one was*. Raw audio is turned into numbers on the spot and discarded.

It was built for two purposes:

1. **Am I being noisy?** Loudness alone does not tell you whether a sound bothers people nearby; the *kind* of sound matters.
   A 88 dB bump and a 60 dB conversation look the same in a plain dB log. Here they don't.
2. **A lifelog for Muse.** Even a plain loudness log reveals when you woke up, cooked, talked, or worked.
   With sound classes, it becomes a readable record of your day that your AI agent ("Muse") can use —
   for example, to know whether you're in the room before it speaks up.

> The name: *Muse listens.* Subject + verb — the agent is the one listening, and that's the point of the app.

## What it records (and what it doesn't)

| Recorded | Not recorded |
| --- | --- |
| Per-second levels: overall, peak, and per class (voice / impact / mechanical / other) | Raw audio, in any form |
| The classifier's top label and confidence | Transcripts or words |
| Derived segments, events, daily summary, and a "current state" file | Anything sent over the network |

Levels are **estimated dB** (dBFS + 100, same convention as [DeciBar](https://github.com/gostonx/DeciBar)), not calibrated SPL.
Classification uses Apple's on-device [SoundAnalysis](https://developer.apple.com/documentation/soundanalysis) classifier,
plus a light signal-processing check (sharp rise + fast decay) for impacts.

## Install

Requires macOS 15 or later (Apple silicon or Intel).

### Download (prebuilt)

1. Get `MuseListens-x.y.z-macos.zip` from [Releases](https://github.com/reinforce-lab/MuseListens/releases/latest),
   unzip it, and move `MuseListens.app` to `~/Applications`.
2. The app is **not notarized** (no paid Apple Developer ID), so macOS blocks the first launch.
   Go to **System Settings › Privacy & Security**, scroll down, and click **Open Anyway**.
   (Or: `xattr -dr com.apple.quarantine ~/Applications/MuseListens.app`.)
3. Allow microphone access when asked.

Release zips are built from the tagged source by GitHub Actions and carry a
[build provenance attestation](https://docs.github.com/actions/security-for-github-actions/using-artifact-attestations):
`gh attestation verify MuseListens-x.y.z-macos.zip -R reinforce-lab/MuseListens`.
They are ad-hoc signed, so macOS may ask for microphone access again after an update.

### Build from source

Requires Xcode 16 or later (Swift 6 toolchain).

```sh
git clone https://github.com/reinforce-lab/MuseListens.git
cd MuseListens
scripts/build-app.sh --install     # builds and copies to ~/Applications/MuseListens.app
open ~/Applications/MuseListens.app
```

The script signs with your first "Apple Development" certificate if you have one (keeps the microphone permission
stable across rebuilds), otherwise ad-hoc. Override with `SIGN_IDENTITY="..."`.
`scripts/build-app.sh --release` makes the same universal, ad-hoc signed zip as the releases.

### After installing

- The app uses the **system default input device** — pick the mic you want in System Settings › Sound › Input.
- **Launch at login:** open the menu and turn on "ログイン時に起動" (Launch at login).
  Do this *after* the app is in `~/Applications`.

The menu UI is in Japanese. The data files are language-neutral.

## Data

Everything lives in `~/Library/Application Support/MuseListens/`:

| File | What it is | Updated |
| --- | --- | --- |
| `state.json` | Current state: presence estimate, last minute, today so far | about every minute |
| `exports/sound-summary-YYYY-MM-DD.csv` | One day at a glance: time and max level per class, first/last activity | daily |
| `exports/sound-segments-YYYY-MM-DD.csv` | Runs of the same dominant class (`start, end, main_class, avg_db, max_db`) | daily |
| `exports/sound-events-YYYY-MM-DD.csv` | Stretches where a class exceeded its threshold | daily |
| `exports/sound-log-YYYY-MM-DD.csv` | One row per second (the canonical record) | daily |
| `muselistens.sqlite` | Internal database; copy it and query with SQL | continuously |
| `class-map.json` | Classifier label → class mapping. Edit it; reloaded within a minute | by you |

- A day's CSV files are written automatically after the day ends (at launch, and within ~10 minutes after midnight).
  On the first day `exports/` does not exist yet. Export *today so far* from the menu; that partial file is rewritten
  once the day is over.
- The database is in WAL mode. Copy it together with `-wal`/`-shm`, or rely on the per-minute checkpoint and copy the main
  file alone (up to ~1 minute behind). Open a copy normally or with `?immutable=1`, not with a plain read-only flag.
- Daily files are never deleted automatically (a day is roughly 10–20 MB for the per-second CSV, and about the same in the database).
- Timestamps are ISO 8601 with the Mac's local UTC offset (e.g. `2026-11-28T07:38:00+09:00`).
- Every file carries `schema_version`. The schema may change between versions; old DB tables are kept aside, not converted.

Full column definitions: [docs/SPEC.md](docs/SPEC.md). For your AI agent: [docs/FOR-MUSE.md](docs/FOR-MUSE.md).

## Tuning the classes

`class-map.json` maps SoundAnalysis labels (about 300, list them with `--labels`) to the four classes.
The classes are meant to be grown while you use the app: when something is misfiled, move its label and bump `version`.
Each per-second row records which `class_map` version produced it, so before/after stays distinguishable.

Keyboard (`typing_computer_keyboard`), footsteps (`person_walking`), air conditioning (`air_conditioner`) and similar
are not separate classes yet, but they are kept in the `top_label` column, and the top five classifier labels of every second are kept in the
`labels` column (e.g. background music while you work), as material for growing the classes later.

## Command line

```sh
B=~/Applications/MuseListens.app/Contents/MacOS/MuseListens
$B --analyze recording.wav      # per-second results for an audio file (nothing is stored)
$B --export 2026-11-28          # write that day's CSV files from the database
$B --state                      # write state.json now and print it
$B --labels                     # classifier labels and where the current map sends them
```

## Tests

```sh
swift test
```

Requirements are numbered (F1.1, D2, N3, …) and each test name starts with the ID it verifies.
The mapping is in [docs/SPEC.md](docs/SPEC.md). Tests feed synthesized signals (tones, noise, decaying bursts,
syllable-like envelopes); no microphone or recordings are needed. CI runs them on every push.

## Privacy

- No raw audio is written anywhere — the pipeline keeps one second of running sums, then discards it.
- No network code for your data. Data stays on your Mac until you choose to hand files to your agent.
  The one exception is the optional BGM player, which loads NHK radio on-demand pages (and nothing else) to play music;
  nothing recorded is sent to them. Key-based ducking watches only whether the configured key is pressed.
- The lifelog is more revealing than a loudness log; treat the data folder like any personal record.

## License

MIT — see [LICENSE](LICENSE).
