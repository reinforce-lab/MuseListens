<p align="center"><img src="docs/icon.png" width="128" alt="MuseListens のアイコン"></p>

# MuseListens

[English](README.md) | **日本語** · [紹介ページ](https://reinforce-lab.github.io/MuseListens/ja/)

部屋の音を、**あなたの AI エージェントが読めるライフログ** にする macOS のメニューバー常駐アプリです。
音声そのものは一切保存しません。

MuseListens は1秒ごとに、聞こえた音を4つの粗い種類に分けます。
**声**、**衝撃音**（ぶつかる・叩く・物を置く）、**機械・家電音**（グラインダー・掃除機・家電）、**その他** です。
そして **種類ごとの大きさ** を記録します。音声はその場で数値に変えて、捨てます。

作った目的は2つです。

1. **自分の音がうるさくないか。** 迷惑かどうかは音量だけでは決まらず、音の種類で変わります。
   ぶつかった音の 88 dB と、会話の 60 dB は、音量だけの記録では区別がつきません。ここでは区別できます。
2. **Muse のためのライフログ。** 音量だけの記録でも、起きた時刻、料理、会話、作業の時間帯の気配が見えます。
   音の種類が加われば、AI エージェント（Muse）が読める一日の記録になります。
   たとえば、あなたが部屋にいるかどうかを見てから声をかける、といった使い方ができます。

> 名前について: *Muse listens*（Muse が聞いている）。主語と動詞で、聞いているのがエージェントだと分かる名前にしました。

## 記録するもの、しないもの

| 記録する | 記録しない |
| --- | --- |
| 1秒ごとのレベル: 全体、ピーク、種類別（声 / 衝撃 / 機械 / その他） | 音声（どんな形でも） |
| 分類器の最上位ラベルと確からしさ | 文字起こしや言葉 |
| そこから作る区間、イベント、日次要約、「今の状態」ファイル | ネットワークへの送信 |

レベルは **推定 dB**（dBFS + 100。[DeciBar](https://github.com/gostonx/DeciBar) と同じ換算）で、校正された音圧レベルではありません。
分類には Apple の端末上の [SoundAnalysis](https://developer.apple.com/documentation/soundanalysis) を使い、
衝撃音は軽い信号処理（急な立ち上がりと速い減衰）で補っています。

## 導入

macOS 15 以降（Apple silicon / Intel）。

### ダウンロード（ビルド済み）

1. [Releases](https://github.com/reinforce-lab/MuseListens/releases/latest) から `MuseListens-x.y.z-macos.zip` を取得して展開し、
   `MuseListens.app` を `~/Applications` へ移します。
2. このアプリは **Apple の公証を受けていません**（作者は有料の Developer ID を持っていません）。そのため初回起動はブロックされます。
   **システム設定 › プライバシーとセキュリティ** の下の方にある **このまま開く** を押してください。
   （ターミナルなら `xattr -dr com.apple.quarantine ~/Applications/MuseListens.app`）
3. マイクの許可を求められたら許可します。

配布する zip は、タグのソースから GitHub Actions がビルドし、
[ビルドの来歴の証明](https://docs.github.com/ja/actions/security-for-github-actions/using-artifact-attestations) を付けています。
`gh attestation verify MuseListens-x.y.z-macos.zip -R reinforce-lab/MuseListens` で確かめられます。
ad-hoc 署名なので、更新のたびにマイクの許可を求められることがあります。

### ソースからビルド

Xcode 16 以降（Swift 6）が必要です。

```sh
git clone https://github.com/reinforce-lab/MuseListens.git
cd MuseListens
scripts/build-app.sh --install     # ビルドして ~/Applications/MuseListens.app に置く
open ~/Applications/MuseListens.app
```

Apple Development 証明書があれば、それで署名します（作り直してもマイクの許可が保たれやすくなります）。無ければ ad-hoc 署名です。
`SIGN_IDENTITY="..."` で指定もできます。`scripts/build-app.sh --release` で、リリースと同じユニバーサル・ad-hoc 署名の zip を作れます。

### 導入のあと

- 入力は **システムの既定の入力デバイス** です。使いたいマイクを、システム設定 › サウンド › 入力 で選んでください。
- **ログイン時に起動:** メニューの「ログイン時に起動」をオンにします。`~/Applications` に置いてから行ってください。

メニューの表示は日本語です。データファイルは言語に依存しません。

## データ

すべて `~/Library/Application Support/MuseListens/` にあります。

| ファイル | 内容 | 更新 |
| --- | --- | --- |
| `state.json` | 今の状態: 在室の推定、直近1分、今日の途中集計 | 約1分ごと |
| `exports/sound-summary-YYYY-MM-DD.csv` | 一日の要約: 種類ごとの時間と最大レベル、最初と最後の生活音 | 日次 |
| `exports/sound-segments-YYYY-MM-DD.csv` | 同じ種類が続いた区間（`start, end, main_class, avg_db, max_db`） | 日次 |
| `exports/sound-events-YYYY-MM-DD.csv` | 種類ごとに閾値を超えた区間 | 日次 |
| `exports/sound-log-YYYY-MM-DD.csv` | 1秒1行の記録（正本） | 日次 |
| `muselistens.sqlite` | 内部データベース。コピーすればそのまま SQL で引けます | 常時 |
| `class-map.json` | 分類器のラベル → 種類 の対応表。書き換えると約1分以内に読み直します | 利用者が編集 |

- その日の CSV は、日が終わってから自動で書き出します（起動時と、日付が変わってから約10分以内）。使い始めた初日は `exports/` がまだありません。
  今日の途中までの分はメニューから書き出せます。その途中のファイルは、日が明けたら完全な内容に書き直します。
- DB は WAL モードです。`-wal`・`-shm` と一緒にコピーするか、約1分ごとのチェックポイントを頼りに本体だけをコピーしてください（遅れは約1分）。
  コピーは普通に開くか `?immutable=1` 付きで開きます（ただの読み取り専用では開けません）。
- 日次ファイルは自動では削除しません（秒データのCSVは1日およそ10〜20MB、DBも同程度）。
- 時刻は ISO 8601 で、Mac のタイムゾーンのオフセット付きです（例 `2026-11-28T07:38:00+09:00`）。
- すべてのファイルに `schema_version` があります。版が変わっても過去の DB の表は変換せず、別名で残します。

列の定義は [docs/SPEC.md](docs/SPEC.md)、AI エージェント向けの説明は [docs/FOR-MUSE.md](docs/FOR-MUSE.md) にあります。

## 分類を育てる

`class-map.json` は、SoundAnalysis のラベル（約300種。`--labels` で一覧）を4つの種類へ対応させる表です。
使いながら育てる前提です。分類が違っていたらラベルを移し、`version` を上げてください。
1秒ごとの行には、どの版の表で分類したか（`class_map`）が残るので、直す前と後を区別できます。

キーボード（`typing_computer_keyboard`）、足音（`person_walking`）、エアコン（`air_conditioner`）などは、今は種類としては分けていません。
ただし `top_label` 列に残り、さらに毎秒の分類器ラベル上位5件が `labels` 列に残ります（作業中に流れている音楽など）。後から種類を増やすときの手がかりになります。

## コマンドライン

```sh
B=~/Applications/MuseListens.app/Contents/MacOS/MuseListens
$B --analyze recording.wav      # 音声ファイルを1秒ごとに解析して表示（保存はしない）
$B --export 2026-11-28          # その日の CSV を DB から書き出す
$B --state                      # state.json を今の時刻で書いて表示
$B --labels                     # 分類器のラベルと、今の対応表での行き先
```

## テスト

```sh
swift test
```

要件には番号（F1.1、D2、N3 など）を振り、各テスト名の先頭に、確かめている要件の番号を付けています。
対応表は [docs/SPEC.md](docs/SPEC.md) にあります。テストには合成した信号（正弦波、ノイズ、減衰する衝撃、音節状の包絡）を使うので、
マイクや録音は要りません。push のたびに CI で実行します。

## プライバシー

- 音声はどこにも書き出しません。処理中に保持するのは1秒分の集計値だけで、その秒が終われば捨てます。
- 記録したデータを送るネットワーク通信のコードはありません。データは、あなたがエージェントに渡すまで Mac の中にあります。
  例外は任意の BGM プレイヤーで、音楽を流すために NHK の聞き逃しのページ（だけ）を読み込みます。記録したデータをそこへ送ることはありません。キーでのダッキングは、設定したキーが押されているかだけを見ます。
- 音量だけの記録より多くのことが分かるライフログです。データのフォルダは、ほかの個人的な記録と同じように扱ってください。

## ライセンス

MIT — [LICENSE](LICENSE) を参照。
