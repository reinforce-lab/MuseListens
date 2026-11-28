# MuseListens 仕様と検証（schema_version 2）

この文書は、要件の項目に ID を振り、それぞれを **どのテストで確かめているか** を対応づけたものです。
テストは `swift test` で実行でき、テスト名の先頭に同じ ID が付いています（例: `F1.4 短く減衰する音（ぶつかる音）は、その秒だけ衝撃音になる`）。
GitHub Actions でも push のたびに実行します。

音は合成した信号（正弦波・ノイズ・減衰するバースト・音節状の包絡）で与え、マイクや録音ファイルは使いません。
自動テストで確かめにくい項目（メニューバーの表示、ログイン時起動、実際の部屋の音での分類精度）は「手動確認」として別に挙げています。

## 1. 要件とテストの対応

### F1 音の種類への分離と、種類ごとの大きさの記録

| ID | 要件 | テスト |
| --- | --- | --- |
| F1.1 | 記録上の分類は 声 / 衝撃音 / 機械・家電音 / その他・環境音 の4つ | `F1_ClassificationTests`: 4分類、代表ラベルの対応（12件）、silence は分類なし |
| F1.2 | 毎秒、種類ごとのレベル(dB)と全体レベルを記録する | 全体レベルとピークの値（正弦波で理論値と照合）、種類別レベルは全体を超えない |
| F1.3 | 分類器ラベル→分類の対応表はコードに埋め込まず、設定として差し替えられる | 既定表の書き出し、書き換えの反映、壊れた表は直前を維持、未知の分類名の注意、各秒に表の版が残る |
| F1.4 | 衝撃音は波形のピーク性の軽い信号処理で補う | ぶつかる音はその秒だけ衝撃音、持続音は衝撃音にならない、音節状の音（話し声の代わり）は衝撃音にならない |

### F2 記録は特徴量の時系列

| ID | 要件 | テスト |
| --- | --- | --- |
| F2.1 | 生の音声は保存しない。保存するのは特徴量の数値とラベルだけ | DBの全列が INTEGER/REAL/TEXT（音声を入れる列が無い）、1秒レコードの項目一覧、音声をファイルに書くAPIがソースに無い |
| F2.2 | 時間解像度は1秒 | N秒の入力からN行、時刻が1秒刻み |

### F3 本人がその場で見る（メニューバー）— 手動確認

| ID | 要件 | 確認方法 |
| --- | --- | --- |
| F3.1 | メニューバーに現在のレベルと主な音の種類が出る | 起動してメニューバーの表示を見る |
| F3.2 | 直近の大きなイベントが見える | メニューを開き「直近のイベント」を見る（1分以内のイベントでアイコンが警告に変わる） |

### F4 Museが「今の状態」を読める口（状態ファイル）

| ID | 要件 | テスト |
| --- | --- | --- |
| F4.1 | `updated_at`・現在の主体・直近1分の平均/最大・最後の生活音・在室推定・今日の種類別累計を含む | 必要な項目がそろう、`updated_at` が書いた時刻（ISO 8601） |
| F4.2 | 在室の推定（直近数分以内に生活音があるか、程度の粗いもの） | 直近10分に生活音→present、環境音だけ→absent、記録なし→unknown |
| F4.3 | 小さなファイル（数KB） | 30分ぶんの記録があっても 8KB 未満 |
| F4.4 | 約1分間隔で更新 | 手動確認（`updated_at` が1分ごとに進む） |

### D Muse向けのデータ形式

| ID | 要件 | テスト |
| --- | --- | --- |
| D1 | 秒データCSV `sound-log-YYYY-MM-DD.csv`（UTF-8、1行=1秒、要件の列、ISO 8601、該当音なしは空欄、schema_version） | ファイル名、列、時刻形式、空欄、全行の schema_version |
| D2 | 区間CSV `sound-segments-YYYY-MM-DD.csv`（start, end, main_class, avg_db, max_db） | 列、まとめ方（短い割り込みの吸収、記録の途切れで切る） |
| D3 | 日次要約 `sound-summary-YYYY-MM-DD.csv`（種類ごとの合計時間・最大レベル、最初と最後の音） | 行の並び、値（合計秒数、主体の秒数、最大、イベント数、最初/最後の生活音） |
| D4 | 内部DBはコピーすればそのままSQLで引けるSQLite | コピーを読み取り専用で開いて集計できる、スキーマ版の変更で古い表を退避 |
| D5 | （追加）種類ごとのイベント `sound-events-YYYY-MM-DD.csv` | 閾値・最短時間・途切れ許容 |

### N 非機能要件

| ID | 要件 | テスト |
| --- | --- | --- |
| N1 | 計算負荷が小さい／データ量は1日数MB級 | 60秒の音声を10秒未満で処理（実測は1秒未満）、秒データCSVは1行120バイト以下 |
| N2 | スキーマに版を持たせる（互換維持は必須でない） | schema_version の存在、全CSV行への記入、DBの退避（D4） |
| N3 | 記録はローカルのみ、クラウド送信なし | ネットワーク送信のAPI（`URLSession`・`Network` 等）がソースに無い |
| N4 | 日次ファイルを自動削除しない | ファイル削除のAPI（`removeItem` 等）や `DELETE FROM` がソースに無い |

### 手動確認（実機）

| 項目 | 確認方法 |
| --- | --- |
| マイク入力 | メニューの状態表示に入力デバイス名が出る（Studio Display のマイクなど） |
| ログイン時起動 | `~/Applications` に置き、メニューの「ログイン時に起動」をオンにして再ログイン |
| 実際の音での分類 | `MuseListens --analyze <録音>` で1秒ごとの結果を見る。誤りは `class-map.json` で直す |

## 2. 設計

### 処理の流れ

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

### 4分類への潰し方（対応表 `class-map.json`）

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
- `MuseListens --labels` でラベル一覧と、今の表での行き先が見られるコーヒーグラインダー専用のラベルは無いので、`blender` / `power_tool` / `drill` / `electric_shaver` / `hair_dryer` 等を機械・家電音に入れている。

### 種類ごとのレベルの決め方（粗い近似）

1. **衝撃音**: 10msフレームで見て、次をすべて満たす秒
   - 最大フレームが 55dB 以上
   - クレスト（最大フレーム − 中央値）が 15dB 以上（声の確からしさが 0.7 以上なら 20dB 以上）
   - 30ms以内に 12dB 以上立ち上がり、80ms後に 10dB 以上減衰している
   - または、分類器が衝撃系ラベルを 0.5 以上で出し、クレスト 8dB 以上・立ち上がり 6dB 以上

   `impact_db` = 最大フレームのレベル（10msの短時間レベル）。
2. **連続音**（声・機械・その他）: 衝撃のフレームを除いたエネルギーを、確からしさが閾値以上の種類（声・機械 0.3、その他 0.5）に、確からしさの比で按分する。
   どれも閾値未満なら、全量を `other` に入れる（ただし `silence` が 0.5 以上なら全種類空欄）。

閾値はすべて `Config.swift` にある。

### CSV: `sound-log-YYYY-MM-DD.csv`（1行＝1秒、UTF-8）

| 列 | 内容 |
| --- | --- |
| `timestamp` | その秒の開始時刻。ISO 8601、Macのタイムゾーンのオフセット付き（日本なら `+09:00`） |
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

### CSV: `sound-events-YYYY-MM-DD.csv`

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

### 生活音（activity）と在室推定

「生活音があった秒」= 声が 45dB 以上、または衝撃音あり、または全体が 50dB 以上。
空調・空気清浄機だけの状態（40〜45dB）は数えない。静かに読書している時間は不在と区別できない（粗い推定）。
在室推定は「直近10分以内に生活音があったか」。

### CSV: `sound-segments-YYYY-MM-DD.csv`

`dominant_class` が同じ秒の連続を1区間にまとめたもの。3秒未満の区間は直前の区間に吸収し、吸収の結果同じ種類が隣り合えばつなぐ。
記録が途切れた所（アプリ停止など）では必ず切る。そのため一瞬の衝撃音は区間には現れにくい（衝撃音は events 側を見る）。

| 列 | 内容 |
| --- | --- |
| `start` `end` | 区間の開始・終了（`end` は排他的） |
| `main_class` | `voice` / `impact` / `mechanical` / `other` / `silence` |
| `avg_db` `max_db` | 区間内の `overall_db` のエネルギー平均・最大 |
| `duration_s` | 秒数 |
| `schema_version` | 2 |

### CSV: `sound-summary-YYYY-MM-DD.csv`

1行＝1項目。`item` は次の7つ。

| item | `seconds` | `dominant_seconds` | `max_db` `avg_db` | `first_at` `last_at` | `events` |
| --- | --- | --- | --- | --- | --- |
| `recorded` | 記録があった秒数 | — | `overall_db` | 最初・最後の記録 | イベント総数 |
| `activity` | 生活音があった秒数 | — | その秒の `overall_db` | 最初・最後の生活音 | — |
| `voice` `impact` `mechanical` `other` | その種類が鳴っていた秒数 | 主体だった秒数 | その種類のレベル | その種類の最初・最後 | その種類のイベント数 |
| `silence` | 静かだった秒数 | 同じ | — | 最初・最後 | — |

列: `date, item, seconds, dominant_seconds, max_db, avg_db, first_at, last_at, events, schema_version`

### 状態ファイル `state.json`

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

### 今後の分類の広げ方（v1 では作り込まない）

- キーボード（`typing_computer_keyboard`）、足音（`person_walking`）、エアコン（`air_conditioner`）などは SoundAnalysis にラベルがある。今は `top_label` 列に残るので、分類を増やすときの材料になる
- 自分の声と他人の声の区別、スピーカーからの再生音の区別は、SoundAnalysis だけでは難しい。再生音は Mac の出力側の音量（システム出力）と突き合わせる方法が候補

### SQLite

`samples`（`ts` = UNIX秒が主キー、他はCSVと同名の列、空欄は NULL）、`events`、`meta(schema_version)`。
スキーマ版が変わると、古い表は `samples_v<旧版>` などへ改名して残し、新しい表を作る（互換は維持しない）。
