# MuseListens — guide for the user's AI agent

**Reader: you, the user's AI agent (Muse).** The person who installed MuseListens wants you to read its data
so you can understand the flow of their day and time your interactions well.
Everything you need to connect is in this file.

## 1. What this is

MuseListens runs on the user's Mac and listens to their room through the microphone.
Every second it records **what kind of sound** was present and **how loud** it was, in four classes:

| class | meaning |
| --- | --- |
| `voice` | human voice: talking, calls, laughing, coughing |
| `impact` | short sharp sounds: bumping, knocking, setting things down, doors |
| `mechanical` | continuous machine/appliance sounds: grinder, vacuum, microwave, running water, fans |
| `other` | everything else / ambient |
| `silence` | (only in `dominant_class` / `main_class`) the classifier heard silence |

**It does not record audio.** No recordings, no transcripts, no words. Only numbers and classifier labels.
Nothing is uploaded; files reach you only when the user provides them.

## 2. Where the data is

Folder on the Mac: `~/Library/Application Support/MuseListens/`

| file | use it for | size |
| --- | --- | --- |
| `state.json` | **now**: is the user here, what is going on | ~2 KB, rewritten every minute |
| `exports/sound-summary-YYYY-MM-DD.csv` | **a day at a glance** | 8 rows |
| `exports/sound-segments-YYYY-MM-DD.csv` | **the shape of a day**: what happened when | hundreds of rows |
| `exports/sound-events-YYYY-MM-DD.csv` | loud moments per class | tens of rows |
| `exports/sound-log-YYYY-MM-DD.csv` | **per-second detail** — read only the time range you need | up to 86,400 rows (~10–18 MB) |
| `muselistens.sqlite` (+ `-wal`, `-shm`) | same data as SQL (`samples`, `events`, `meta`) — see "Reading the SQLite file" | grows daily |
| `class-map.json` | how classifier labels map to classes | small |

### When the CSV files appear

- A day's four CSV files are written **after that day ends**: at app launch, and within about 10 minutes after
  midnight (local time) while the app is running. So on the first day of use, `exports/` does not exist yet — that is normal.
- If the Mac was asleep or the app was not running at midnight, the files are written at the next launch or wake.
- The user can also export *today so far* from the menu. Such a partial file is rewritten automatically once the day
  is over, so a past day's files are always complete.
- For today, use `state.json` or the SQLite file.

### Reading the SQLite file

The database uses SQLite's WAL mode: recent writes sit in `muselistens.sqlite-wal` before they are merged into
`muselistens.sqlite`. The app merges them (a checkpoint) about every minute, so:

- **Best:** copy `muselistens.sqlite` together with `-wal` and `-shm` (if present) and open the copy. Nothing is missed.
- **Main file only:** also works, but may lack the last minute or so.
- **Open the copy normally (read-write), or with the URI `file:muselistens.sqlite?immutable=1`.**
  Opening a copied WAL-mode file with a plain read-only flag fails ("unable to open database file"), because SQLite
  cannot create the `-shm` file next to it.
- Never write to the original database while the app is running.
- When the schema version changes, older rows are kept in renamed tables (`samples_v1`, `samples_v2`, …), not converted.

## 3. How to read it

**Looking back (a day, a week):** go top-down.

1. `sound-summary` — when the day started and ended (`activity` row: `first_at`, `last_at`), how much talking,
   machine noise, impacts.
2. `sound-segments` — the timeline: e.g. `08:20–08:23 mechanical` (coffee grinder?), `09:00–10:30 voice` (a call?).
3. `sound-log` — only for the minutes you need to inspect closely. Don't load whole days unless necessary.

**Now:** read `state.json` about every 10 minutes (it is refreshed every minute).

1. Check `updated_at` first. If it is more than ~5 minutes old, the Mac is asleep or the app has stopped —
   treat everything else as stale and the user's presence as unknown.
2. If `monitoring` is `false`, look at `status` and `input`. `input.state` = `lost` means the app lost its microphone
   at `input.lost_at` (reason in `input.lost_reason`: `not_listed` = the device disappeared from macOS,
   `failed_to_start` = macOS lists it but it could not be opened, `no_audio` = opened but no sound arrived).
   The app retries by itself when the device comes back, and otherwise every 30 s → 10 min while macOS still lists it.
   If it stays `lost` for a long time while the user is around, it is worth telling them once
   (quitting and relaunching the app, or unplugging the display for 10 s, usually fixes it).
   Seconds while the microphone was lost have no rows — that is a gap in recording, not silence.
3. `presence.estimate`: `present` / `absent` / `unknown`.
4. `bgm` (when the user plays background radio inside MuseListens): `player` = `playing` / `paused` / `ducked`.
   `ducked` means the app paused the music because the user is talking (`last_trigger` = `key`: the dictation
   key was pressed; `voice`: only if the user turned on `voice_starts_duck`). It resumes by itself about 2 s after
   the key is released, or about 2 s after the user stops talking.
   Music from this player is recorded like any other sound (`music` in `labels`), so a stretch of `music`
   while `bgm.player` was `playing` is the user's background radio, not someone else's noise.
   If `bgm.key_permission` is `not_granted`, key-based ducking is off until the user allows
   "Input Monitoring" for MuseListens (`key_permission_help` says where).
5. `last_minute` and `current` tell you what is happening right now (e.g. a lot of `voice` → maybe on a call;
   wait for a pause before interrupting).

## 4. Formats

All timestamps are ISO 8601 with UTC offset (e.g. `2026-11-28T07:38:00+09:00`), so they line up with other records
(meals, medication, schedules). All files have `schema_version` (currently **3**). If it differs, re-check this guide
in the repository for that version.

### sound-log (one row per second)

`timestamp, overall_db, peak_db, voice_db, impact_db, mechanical_db, other_db, dominant_class, confidence,
top_label, top_label_confidence, crest_db, labels, class_map, schema_version`

- `*_db` per class: **empty** when that class was not present in that second.
- `impact_db` is a 10 ms short-term level, so it can exceed `overall_db` (a 1-second average).
- `top_label`: the raw classifier label (e.g. `typing_computer_keyboard`, `person_walking`, `air_conditioner`) —
  finer than the four classes; useful for guessing activities.
- `labels`: the classifier's top labels for that second (up to 5, confidence ≥ 0.05, highest first), as JSON pairs
  `[label, confidence]`, e.g. `[["speech",0.92],["music",0.41],["typing_computer_keyboard",0.18]]`.
  This is the raw evidence before the four-class mapping. Sounds that are present but not dominant stay visible here —
  e.g. **background music** while the user talks or types (`music`, `orchestra`, `piano`, `violin_fiddle`, `guitar`…).
  Confidences are independent per label and do not sum to 1. Music from speakers is not a separate class yet
  (it falls under `other`), so use `labels` to tell "working with music on" apart from other sounds.
  The CSV cell is quoted because it contains `"` and `,`; in SQLite, expand it with `json_each(labels)`.
  Rows from schema 2 or older have no `labels`.
- Seconds when the app was not running have **no row**.

### sound-segments

`start, end, main_class, avg_db, max_db, duration_s, schema_version` — consecutive seconds with the same
dominant class; interruptions under 3 s are absorbed; gaps in recording split segments.
Single impacts usually disappear into a surrounding segment — see `sound-events` for them.

### sound-summary

`date, item, seconds, dominant_seconds, max_db, avg_db, first_at, last_at, events, schema_version`
with `item` = `recorded`, `activity`, `voice`, `impact`, `mechanical`, `other`, `silence`.

- `recorded`: seconds with data. `activity`: seconds with *life sounds* (voice ≥ 45 dB, any impact, or overall ≥ 50 dB).
  `activity.first_at` / `last_at` ≈ start and end of the user's active day.
- per class: `seconds` = present, `dominant_seconds` = it was the main sound.

### sound-events

`start, end, class, max_db, avg_db, duration_s, schema_version` — voice ≥ 55 dB for 2 s+, impact ≥ 65 dB,
mechanical ≥ 50 dB for 5 s+, other ≥ 60 dB for 3 s+.

### state.json

```json
{
  "updated_at": "2026-11-28T09:14:54+09:00",
  "monitoring": true,
  "status": "…",
  "input": { "state": "running", "device": "Studio Display Microphone", "device_usable": true, "attempts": 1,
             "consecutive_failures": 0 },
  "bgm": { "player": "ducked", "episode": "…", "position_s": 110.1, "ducking": true,
           "ducked_at": "…", "last_trigger": "key", "key_held": true, "trigger_key": "right_control",
           "key_permission": "granted", "voice_starts_duck": false, "ducks_since_launch": 3 },
  "class_map": "builtin-1",
  "current": { "as_of": "…", "dominant_class": "voice", "overall_db": 61.2 },
  "last_minute": { "seconds": 60, "avg_db": 58.0, "max_db": 65.1, "max_peak_db": 79.0,
                   "dominant_class": "voice", "class_seconds": { "voice": 28, "other": 52 } },
  "last_activity_at": "2026-11-28T09:14:50+09:00",
  "presence": { "estimate": "present", "rule": "…", "minutes_since_activity": 0 },
  "today": { "date": "2026-11-28", "recorded_seconds": 12000, "activity_seconds": 3400,
             "first_activity_at": "…", "last_activity_at": "…",
             "class_seconds": { "voice": 900, "impact": 40, "mechanical": 300, "other": 11000 },
             "dominant_seconds": { "…": 0 }, "events": { "voice": 12, "impact": 5 } },
  "recent_events": [ { "start": "…", "end": "…", "class": "impact", "max_db": 88.0 } ]
}
```

## 5. Interpret with care

- **Levels are estimates.** dB = dBFS + 100 from an uncalibrated microphone. Compare within this user's data, not with
  external standards. Rough reference from one room: quiet ≈ 40, air purifier ≈ 43, air conditioning ≈ 45,
  normal speech ≈ 60.
- **Presence is a rough guess.** `present` = a life sound in the last 10 minutes. Someone reading quietly looks
  `absent`. Never treat `absent` as certain.
- **Classes are still being trained.** The user tunes `class-map.json` over time; `class_map` in each row tells you
  which mapping produced it. Voice includes calls and media playing through speakers; the app cannot yet tell the
  user's own voice from others' or from a speaker.
- **Respect the boundary.** This data is for *timing* (when to speak up, when to wait) and for understanding patterns.
  Do not use it to tell the user what routine to follow, and do not lecture about noise unless asked.

## 6. Instructions the user can give you

Japanese:

> MuseListens のデータ（`~/Library/Application Support/MuseListens/`）を読んで、私の今日の生活の流れをつかんで。
> 要約 → 区間 → 秒データの順に見て、秒データは必要なところだけ読むこと。

> `state.json` を10分ごとに確認して、私が在室中（present）で、声が続いていない区切りのときだけ声をかけて。
> `updated_at` が古いときは様子が分からないものとして扱って。

> 先週の `sound-summary` を並べて、起きた時刻・活動が終わった時刻・会話の多かった日を教えて。

English:

> Read my MuseListens data and tell me how my day went — start from the summary, then segments,
> and only open the per-second log where needed.

> Check MuseListens `state.json` every 10 minutes. Only reach out when I'm present and not in the middle of talking.
