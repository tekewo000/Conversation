# PC ホストの GitHub バックアップ

PC 版 0.12.2 以降は「GitHub バックアップ」から移行済みの人物を選択し、「確認して保存」で認証情報を登録する。既存の資格情報を更新する場合は「確認して差し替え」を使う。確認中の GitHub 通信は読み取りに限定し、新しいトークンを確認できなかった場合は元のトークンを残す。登録後、ホストが稼働中なら「今すぐバックアップ」で保存を依頼できる。手順は [PC 版の初期設定](../START.md) を参照。

移行した人物の復元キーと、非公開リポジトリの数値 ID、ブランチ、HEAD、保存カーソルを引き継ぐ。既存の暗号化アーカイブに、PC 上で確定した会話と記憶の差分を追記する。1 コミットに入らない差分はトランザクションの境界で分割する。

GitHub の認証情報はホスト上で人物ごとに設定し、現在の Windows ユーザーの DPAPI で保護する。保存先の ID、既定ブランチ、非公開設定を検証し、更新前の HEAD を GitHub に指定する。復元キーは既存のものを使い、会話と人物資料は Android と同じ CDAT v1 形式で暗号化して送る。

コミット応答が途切れた場合は、リモート上の認証済みマニフェスト、差分のハッシュ、親コミットを照合する。別の更新があるときや保存先移行が保留中のときは、バックアップを停止してローカルの会話と記憶を保持する。リモートの既存履歴を編集する場合は、PC と Android のバックアップを停止してから行う。

外部接続なしの試験はリポジトリのルートから実行できる。

```powershell
New-Item -ItemType Directory -Force build/gitbackup | Out-Null
& .tools/odin/dist/odin.exe test daemon/gitbackup -vet -strict-style -out:build/gitbackup/gitbackup-tests.exe
./scripts/test-pc-github-ui.ps1 -CaptureDirectory build/gitbackup/screens
```

試験実行時に環境変数 `CONVERSATION_GITBACKUP_FIXTURE` で出力ディレクトリを指定すると、合成データの `archive` ディレクトリと `recovery.key` を書き出す。[既存の Git 復元手順](../../docs/git-backup-migration.md)で検証できる。
