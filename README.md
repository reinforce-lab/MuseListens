# SoundScope

Mac常駐で、仕事部屋の音を **音の種類ごとの大きさの時系列** として記録するアプリ。DeciBar の作り直し。目的は2つ。

1. 迷惑度の確認: 作業中の自分の音（声・生活音）が周囲の迷惑になっていないか
2. 生活状態のライフログ: 在室・不在、起床と就寝の気配、調理、会話、作業の時間帯などを Muse が読み取れるようにする

- 分類: 声 / 衝撃音 / 機械・家電音 / その他・環境音（SoundAnalysis＋軽い信号処理）。ラベル→分類の対応表は設定ファイルで差し替えられる
- 生の音声は保存しない。保存するのは特徴量の数値だけ
- 記録はローカルのみ（SQLite＋1日単位のCSV）。クラウド送信なし

## ビルドと導入

```sh
scripts/build-app.sh            # build/SoundScope.app を作る
scripts/build-app.sh --install  # ~/Applications/SoundScope.app に置く
```

- 署名は Apple Development 証明書があればそれを使う（マイク許可が再ビルドでも保たれやすい）。`SIGN_IDENTITY` で上書き可
- ログイン時の自動起動はメニューの「ログイン時に起動」で切り替える（~/Applications に置いてから有効にする）
- 入力はシステム既定の入力デバイス（Studio Display のマイクを既定にしておく）

## データの場所

`~/Library/Application Support/SoundScope/`

| ファイル | 内容 |
| --- | --- |
| `soundscope.sqlite` | 正本のDB（WAL）。コピーすればそのままSQLで引ける |
| `state.json` | 今の状態（在室推定・直近1分・今日の途中集計）。約1分ごとに更新 |
| `class-map.json` | 分類器ラベル → 分類 の対応表。書き換えると約1分以内に読み直す |
| `exports/sound-summary-YYYY-MM-DD.csv` | 一日の要約（種類ごとの合計時間・最大レベル・最初と最後の音） |
| `exports/sound-segments-YYYY-MM-DD.csv` | 同じ種類が続いた区間の一覧 |
| `exports/sound-events-YYYY-MM-DD.csv` | 種類ごとに閾値を超えた区間（大きな音の記録） |
| `exports/sound-log-YYYY-MM-DD.csv` | 1秒ごとの記録 |

振り返りは summary → segments → log の順に降りていく想定。
過去日のCSVは起動時と日付が変わったときに自動で書き出す。今日の分はメニューの「今日のCSVを書き出す」で。日次ファイルの自動削除はしない。
列の意味は [DESIGN.md](DESIGN.md)。

## コマンドライン（検証用）

```sh
B=build/SoundScope.app/Contents/MacOS/SoundScope
$B --analyze sample.wav                    # 音声ファイルを解析して1秒ごとの結果を表示（DBには書かない）
$B --export 2026-11-28                     # DBからその日のCSVを書き出す
$B --labels                                # 分類器のラベルと、今の対応表での行き先
$B --state                                 # 状態ファイルを今の時刻で書いて表示
SOUNDSCOPE_HOME=/tmp/ss $B --ingest a.wav 2026-11-28T07:38:00+09:00   # 別の保存先へ解析結果を書く
```
