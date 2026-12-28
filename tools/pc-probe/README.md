# Android から PC ホストを試験する

実アプリの登録情報や履歴を使わず、共用エミュレーターで [PC ホスト](../../daemon/README.md) の WebSocket 受付から検索までを確認する。AI の応答だけを固定した `conversationd-offline.exe` を使う。会話処理、暗号化 DB、バックグラウンドの記憶整理、ONNX Runtime、語句と意味の両方を使う検索は通常版と同じ。

リポジトリのルートから Windows PowerShell または PowerShell 7 で実行する。シリアルは起動中の Pixel_9_Pro に合わせる。

```powershell
$t = Get-Content .tools/android-toolchain.json -Raw | ConvertFrom-Json
& $t.Adb devices
& "$($t.Sdk)/emulator/emulator.exe" -list-avds
./tools/pc-probe/test.ps1 -Serial emulator-5554
```

試験用の Android DEX を一時転送する。APK のインストールは行わない。PC は `build/pc-host-probe/<ID>` ごとに分離した保存先で起動し、ADB reverse を通じて接続する。試験後は実行中のホスト、ポート転送、転送した DEX を片付ける。

1. 不正なトークンを拒否し、正しいトークンで接続できることを確認する。
2. 雨の日の好みを送信し、返信に内部状態が混ざらず、記憶整理の終了後に「土砂降り」という別の表現で検索できることを確認する。
3. 続く質問では受付通知の直後に切断する。再接続し、返答と検索結果、重複送信の拒否、差分履歴を確認する。
4. PC プロセスを再起動し、暗号化 DB の再読込と索引の再構築後に同じ確認を行う。

計測は 4 発言・記憶 1 件の合成データを使用する。各回の最初に 10 回準備した後、同じ WebSocket 接続を使って 100 回検索する。Android 上で JSON を作る直前から応答文字列を読み終えるまでの時間を計測する。Tailscale を通る外出先からの遅延や AI の返答時間は含まない。
