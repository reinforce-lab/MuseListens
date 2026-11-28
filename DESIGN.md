# SoundScope 設計メモ（schema_version 2）

## 処理の流れ

```
マイク(AVAudioEngine) → 先頭チャンネルをモノラル化
  ├─ レベル: 1秒の平均二乗(Leq 1s)・ピーク・10msフレームごとのエネルギー（Accelerate）
  └─ 分類: SoundAnalysis .version1（1秒窓・0.5秒ずらし）
→ 1秒レコード → SQLite(samples) ＋ イベント抽出 → SQLite(events)
→ 日単位CSV（log / events / segments / summary）
→ state.json（1分ごと）
```

- dB は DeciBar と同じ換算（dBFS + 100）の **推定値**。校正された dB SPL ではない
- 分類窓は「その秒に半分以上かかる窓」の結果をラベルごとの最大値でまとめる。そのため記録は約1〜2秒遅れて確定する
- 生の音声は1秒を閉じた時点で捨てる。保存しない

## 4分類への潰し方（対応表 `class-map.json`）

SoundAnalysis のラベル（約300種）を、データフォルダの `class-map.json` で4分類へ潰す。コードには既定の表だけを持ち、ファイルが無いときに書き出す。

```json
{
  "version": "builtin-1",
  "default_class": "other",
  "ignore": ["silence"],
  "classes": { "voice": ["speech", ...], "impact": [...], "mechanical": [...], "other": [] }
}
```

- 表に無いラベルは `default_class`、`ignore` のラベルは分類なし
- v1 で使える分類名は `voice` / `impact` / `mechanical` / `other`。それ以外の名前は無視され、メニューに注意が出る
- ファイルを書き換えると、約1分以内に読み直す。読めないときは直前の表を使い続ける
- 1秒レコードの `class_map` 列に表の `version` が残る。表を直すときは `version` も変えると、前後のデータを区別できる
- `SoundScope --labels` でラベル一覧と、今の表での行き先が見られるコーヒーグラインダー専用のラベルは無いので、`blender` / `power_tool` / `drill` / `electric_shaver` / `hair_dryer` 等を機械・家電音に入れている。

## 種類ごとのレベルの決め方（粗い近似）

1. **衝撃音**: 10msフレームで見て、次をすべて満たす秒
   - 最大フレームが 55dB 以上
   - クレスト（最大フレーム − 中央値）が 15dB 以上（声の確からしさが 0.7 以上なら 20dB 以上）
   - 30ms以内に 12dB 以上立ち上がり、80ms後に 10dB 以上減衰している
   - または、分類器が衝撃系ラベルを 0.5 以上で出し、クレスト 8dB 以上・立ち上がり 6dB 以上

   `impact_db` = 最大フレームのレベル（10msの短時間レベル）。
2. **連続音**（声・機械・その他）: 衝撃のフレームを除いたエネルギーを、確からしさが閾値以上の種類（声・機械 0.3、その他 0.5）に、確からしさの比で按分する。
   どれも閾値未満なら、全量を `other` に入れる（ただし `silence` が 0.5 以上なら全種類空欄）。

閾値はすべて `Config.swift` にある。

## CSV: `sound-log-YYYY-MM-DD.csv`（1行＝1秒、UTF-8）

| 列 | 内容 |
| --- | --- |
| `timestamp` | その秒の開始時刻。ISO 8601、`+09:00` 付き |
| `overall_db` | 1秒の等価レベル（推定dB、小数1桁）。下限 20 |
| `peak_db` | 1秒内の最大振幅（推定dB）。DeciBar の peak と同じ定義 |
| `voice_db` `impact_db` `mechanical_db` `other_db` | 種類ごとのレベル（推定dB）。**その秒にその種類の音が無いときは空欄** |
| `dominant_class` | `voice` / `impact` / `mechanical` / `other` / `silence`。衝撃音があった秒は `impact` |
| `confidence` | `dominant_class` の確からしさ（0〜1） |
| `top_label` `top_label_confidence` | 分類器の最上位ラベルとその値（分類の見直し用） |
| `crest_db` | 10msフレームの最大−中央値（dB）。衝撃性の目安 |
| `class_map` | 分類に使った対応表の `version` |
| `schema_version` | 2 |

記録が途切れた秒（アプリ停止中など）は行自体が無い。

## CSV: `sound-events-YYYY-MM-DD.csv`

ある種類のレベルが閾値以上で一定時間続いた区間。

| 列 | 内容 |
| --- | --- |
| `start` `end` | 区間の開始・終了（`end` は最後の秒の終端） |
| `class` | 種類 |
| `max_db` `avg_db` | 区間内のその種類のレベルの最大・エネルギー平均 |
| `duration_s` | 秒数 |
| `schema_version` | 2 |

| 種類 | 閾値 | 最短 | 途切れの許容 |
| --- | --- | --- | --- |
| 声 | 55dB | 2秒 | 2秒 |
| 衝撃音 | 65dB | 1秒 | 0 |
| 機械・家電 | 50dB | 5秒 | 3秒 |
| その他 | 60dB | 3秒 | 2秒 |

## 生活音（activity）と在室推定

「生活音があった秒」= 声が 45dB 以上、または衝撃音あり、または全体が 50dB 以上。
空調・空気清浄機だけの状態（40〜45dB）は数えない。静かに読書している時間は不在と区別できない（粗い推定）。
在室推定は「直近10分以内に生活音があったか」。

## CSV: `sound-segments-YYYY-MM-DD.csv`

`dominant_class` が同じ秒の連続を1区間にまとめたもの。3秒未満の区間は直前の区間に吸収し、吸収の結果同じ種類が隣り合えばつなぐ。
記録が途切れた所（アプリ停止など）では必ず切る。そのため一瞬の衝撃音は区間には現れにくい（衝撃音は events 側を見る）。

| 列 | 内容 |
| --- | --- |
| `start` `end` | 区間の開始・終了（`end` は排他的） |
| `main_class` | `voice` / `impact` / `mechanical` / `other` / `silence` |
| `avg_db` `max_db` | 区間内の `overall_db` のエネルギー平均・最大 |
| `duration_s` | 秒数 |
| `schema_version` | 2 |

## CSV: `sound-summary-YYYY-MM-DD.csv`

1行＝1項目。`item` は次の7つ。

| item | `seconds` | `dominant_seconds` | `max_db` `avg_db` | `first_at` `last_at` | `events` |
| --- | --- | --- | --- | --- | --- |
| `recorded` | 記録があった秒数 | — | `overall_db` | 最初・最後の記録 | イベント総数 |
| `activity` | 生活音があった秒数 | — | その秒の `overall_db` | 最初・最後の生活音 | — |
| `voice` `impact` `mechanical` `other` | その種類が鳴っていた秒数 | 主体だった秒数 | その種類のレベル | その種類の最初・最後 | その種類のイベント数 |
| `silence` | 静かだった秒数 | 同じ | — | 最初・最後 | — |

列: `date, item, seconds, dominant_seconds, max_db, avg_db, first_at, last_at, events, schema_version`

## 状態ファイル `state.json`

約1分ごとに丸ごと書き換える（アトミック）。アプリ終了時にも `monitoring: false` で書く。

| キー | 内容 |
| --- | --- |
| `updated_at` | 書いた時刻。古ければMacが眠っているかアプリが止まっている |
| `monitoring` `status` | 監視中か、状態の説明 |
| `class_map` | 使用中の対応表の版 |
| `current` | 最新の1秒（`as_of`, `dominant_class`, `overall_db`） |
| `last_minute` | 直近60秒の `avg_db` `max_db` `max_peak_db` `dominant_class`（最多）、`class_seconds`（種類ごとの鳴っていた秒数） |
| `last_activity_at` | 最後に生活音があった時刻 |
| `presence` | `estimate`（`present` / `absent` / `unknown`）、`rule`、`minutes_since_activity` |
| `today` | 今日の途中集計（`recorded_seconds`, `activity_seconds`, `first/last_activity_at`, `class_seconds`, `dominant_seconds`, `events`） |
| `recent_events` | 直近1時間のイベント（最大5件、新しい順） |

用途はMuse側のタイミング合わせと生活パターンの把握。生活ルーチンを指示する通知には使わない。

## 今後の分類の広げ方（v1 では作り込まない）

- キーボード（`typing_computer_keyboard`）、足音（`person_walking`）、エアコン（`air_conditioner`）などは SoundAnalysis にラベルがある。今は `top_label` 列に残るので、分類を増やすときの材料になる
- 自分の声と他人の声の区別、スピーカーからの再生音の区別は、SoundAnalysis だけでは難しい。再生音は Mac の出力側の音量（システム出力）と突き合わせる方法が候補

## SQLite

`samples`（`ts` = UNIX秒が主キー、他はCSVと同名の列、空欄は NULL）、`events`、`meta(schema_version)`。
スキーマ版が変わると、古い表は `samples_v<旧版>` などへ改名して残し、新しい表を作る（互換は維持しない）。
