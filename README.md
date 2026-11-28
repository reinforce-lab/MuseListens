# SoundScope

作業中の自分の音（声・生活音）が周囲の迷惑になっていないかを確かめるための、Mac常駐の音監視アプリ。
DeciBar の作り直しで、音量だけでなく **音の種類ごとの大きさ** を1秒ごとに記録する。

- 分類: 声 / 衝撃音 / 機械・家電音 / その他・環境音（SoundAnalysis＋軽い信号処理）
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
| `exports/sound-log-YYYY-MM-DD.csv` | 1秒ごとの記録（1日分） |
| `exports/sound-events-YYYY-MM-DD.csv` | 種類ごとのイベント区間（1日分） |

過去日のCSVは起動時と日付が変わったときに自動で書き出す。今日の分はメニューの「今日のCSVを書き出す」で。
列の意味は [DESIGN.md](DESIGN.md)。

## コマンドライン（検証用）

```sh
B=build/SoundScope.app/Contents/MacOS/SoundScope
$B --analyze sample.wav                    # 音声ファイルを解析して1秒ごとの結果を表示（DBには書かない）
$B --export 2026-11-28                     # DBからその日のCSVを書き出す
$B --labels                                # 分類器のラベルと4分類への対応表
SOUNDSCOPE_HOME=/tmp/ss $B --ingest a.wav 2026-11-28T07:38:00+09:00   # 別の保存先へ解析結果を書く
```
