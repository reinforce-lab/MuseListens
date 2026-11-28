# SoundScope 設計メモ（schema_version 1）

## 処理の流れ

```
マイク(AVAudioEngine) → 先頭チャンネルをモノラル化
  ├─ レベル: 1秒の平均二乗(Leq 1s)・ピーク・10msフレームごとのエネルギー（Accelerate）
  └─ 分類: SoundAnalysis .version1（1秒窓・0.5秒ずらし）
→ 1秒レコード → SQLite(samples) ＋ イベント抽出 → SQLite(events)
→ 日単位CSV
```

- dB は DeciBar と同じ換算（dBFS + 100）の **推定値**。校正された dB SPL ではない
- 分類窓は「その秒に半分以上かかる窓」の結果をラベルごとの最大値でまとめる。そのため記録は約1〜2秒遅れて確定する
- 生の音声は1秒を閉じた時点で捨てる。保存しない

## 4分類への潰し方

SoundAnalysis のラベル（約300種）を `SoundClass.swift` の `ClassMapper` で潰す。対応表に無いラベルは `other`、`silence` は分類なし。
`SoundScope --labels` で一覧が見られる。コーヒーグラインダー専用のラベルは無いので、`blender` / `power_tool` / `drill` / `electric_shaver` / `hair_dryer` 等を機械・家電音に入れている。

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
| `schema_version` | 1 |

記録が途切れた秒（アプリ停止中など）は行自体が無い。

## CSV: `sound-events-YYYY-MM-DD.csv`

ある種類のレベルが閾値以上で一定時間続いた区間。

| 列 | 内容 |
| --- | --- |
| `start` `end` | 区間の開始・終了（`end` は最後の秒の終端） |
| `class` | 種類 |
| `max_db` `avg_db` | 区間内のその種類のレベルの最大・エネルギー平均 |
| `duration_s` | 秒数 |
| `schema_version` | 1 |

| 種類 | 閾値 | 最短 | 途切れの許容 |
| --- | --- | --- | --- |
| 声 | 55dB | 2秒 | 2秒 |
| 衝撃音 | 65dB | 1秒 | 0 |
| 機械・家電 | 50dB | 5秒 | 3秒 |
| その他 | 60dB | 3秒 | 2秒 |

## SQLite

`samples`（`ts` = UNIX秒が主キー、他はCSVと同名の列、空欄は NULL）、`events`、`meta(schema_version)`。
スキーマ版が変わると、古い表は `samples_v<旧版>` などへ改名して残し、新しい表を作る（互換は維持しない）。
