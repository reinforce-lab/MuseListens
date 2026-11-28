Prebuilt universal app (Apple silicon + Intel), macOS 15 or later. Built from this tag by GitHub Actions.
ビルド済みのアプリ（Apple silicon / Intel 両対応、macOS 15 以降）。このタグのソースから GitHub Actions がビルドしたものです。

### Install / 導入

1. Download `MuseListens-x.y.z-macos.zip`, unzip, and move `MuseListens.app` to `~/Applications` (or `/Applications`).
   zip を展開し、`MuseListens.app` を `~/Applications`（または `/Applications`）へ移します。
2. **This app is not notarized by Apple** (the author has no paid Developer ID). The first launch is blocked.
   Open **System Settings › Privacy & Security**, scroll down, and click **Open Anyway** for MuseListens.
   **Apple の公証を受けていません**（作者は有料の Developer ID を持っていません）。初回起動はブロックされるので、
   **システム設定 › プライバシーとセキュリティ** の下の方にある MuseListens の **このまま開く** を押してください。
   - Terminal alternative / ターミナルなら: `xattr -dr com.apple.quarantine ~/Applications/MuseListens.app`
3. Allow microphone access. Turn on "ログイン時に起動" (launch at login) from the menu if you want.
   マイクを許可します。必要ならメニューの「ログイン時に起動」をオンに。

The app is ad-hoc signed, so macOS may ask for microphone access again after each update.
ad-hoc 署名のため、更新のたびにマイクの許可を求められることがあります。

### Verify / 検証

```sh
shasum -a 256 -c MuseListens-x.y.z-macos.zip.sha256
gh attestation verify MuseListens-x.y.z-macos.zip -R reinforce-lab/MuseListens
```

The second command checks that the zip was built by this repository's workflow from this tag.
2つ目は、この zip がこのリポジトリのワークフローでこのタグからビルドされたことを確かめます。

If you prefer, build from source instead: see the README. / ソースからビルドする手順は README にあります。
