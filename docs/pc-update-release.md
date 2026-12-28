# PC 版の配布と更新

## インストール

GitHub Releases で `pc-vX.Y.Z` の `Conversation-X.Y.Z-Windows-x64-Setup.exe` をダウンロードして実行します。インストール先は `%LOCALAPPDATA%\ConversationDesktop` です。既存の PC 版と同じ `%LOCALAPPDATA%\Conversation\Daemon` を使用するため、これまで既定の保存先を使っていた場合は引き継ぎ操作が不要です。`--data` で保存先を指定していた場合は、引き続き同じパスを指定します。

インストール後は、GUI 起動時と8時間ごとに公開済みの安定版を確認します。タスクトレイや設定画面からも「更新を確認」を実行できます。新しい PC 版があれば「ダウンロード」を選び、会話が終わったところで「更新して再起動」を押します。通知だけで再起動することはありません。通信、バックアップ、記憶整理、検索索引の作成中や、モデル設定に未保存の変更があるときは適用を保留します。再起動後は以前の接続先と人物を使います。

更新元は公開リポジトリ `tekewo000/Conversation` の `pc-vX.Y.Z` リリースです。Android 版、下書き、プレリリース、同じバージョン、旧版を除外します。更新情報の署名をアプリ内の公開鍵で検証し、パッケージのサイズと SHA-256 をダウンロード時と適用直前に照合します。初回配布用の Setup.exe には Windows の Authenticode 署名がありません。ZIP 単体での起動とコンソールの `--serve` ではアプリ内の自動更新は行いません。

## ビルドと公開

PowerShell 7.2 以降と .NET SDK を使います。`daemon/VERSION` に PC のバージョンを設定します。公開前に通常の PC ビルド、ホストのテスト、隔離環境での更新試験を行います。

```powershell
pwsh -File scripts/package-pc-update.ps1
```

`build/pc-update/release-<version>` に Setup.exe、`.nupkg`、`releases.win.json`、`conversation-pc-update.json` と `conversation-pc-update.sig` が生成されます。パッケージ作成時に Windows コンソール版の埋め込みバージョンと公開鍵を確認し、GUI 版が同じビルドであることを照合します。公開用の目録は署名してからパッケージのサイズと SHA-256 を再検証します。

署名には作成者の Windows ユーザーに属する、秘密部分をエクスポートできない CNG 鍵を使用します。新規セットアップ時に `pwsh -File scripts/package-pc-update.ps1 -InitializeSigningKey` を実行すると、公開鍵だけを `daemon/updater/public_key.hex` に生成します。公開鍵が存在する場合は、同じ Windows ユーザーの鍵との一致を確認します。

署名鍵を作った Windows ユーザーを失うと、その鍵での次回配信ができなくなります。署名用の環境を変更する場合は、旧鍵で署名できる間に新しい公開鍵を組み込んだ版を配布してください。

公開するコミットを push し、そのコミットを指す `pc-vX.Y.Z` タグを `tekewo000/Conversation` に用意します。PC 版のソースと配布物の入力に未コミットの変更がないことを確認します。

```powershell
pwsh -File scripts/release-pc-update.ps1 -ReleaseNotesFile C:\path\to\pc-release-notes.md
```

公開スクリプトはタグとビルド元のコミットを照合し、同じコミットから生成した成果物を GitHub の下書きに添付します。アップロード状態、サイズ、SHA-256 を確認して公開し、公開後にも確認します。PC 版は GitHub の「Latest」に指定しません。同じ公開コマンドは、同じ成果物が残っていればアップロード途中の下書きから再開できます。

## 隔離した更新試験

旧版と新版のオフライン PC 実行ファイルを、各バージョンを埋め込んで用意します。次のコマンドは `build/pc-update/test-<id>` 内にテスト用のインストールと更新元を作成し、実際の Velopack `Update.exe` を起動してバージョン、インストールされた実行ファイル、テストデータを照合します。

```powershell
pwsh -File scripts/test-pc-update.ps1 -BaseExecutable <旧版の実行ファイル> -OfflineExecutable <新版の実行ファイル>
```

既定の試験バージョンは `0.12.0` から `0.12.1` です。`-FromVersion` と `-ToVersion` で別の組み合わせを選べます。次の例は PC 版 0.12.1 のソースから 2 つの試験用バイナリを作成し、GUI を操作して検証します。

```powershell
./scripts/build-pc.ps1 -OfflineTest
$flags = @('-define:CONVERSATION_PC_CIPHER=true','-define:CONVERSATION_ENCRYPTION_REQUIRED=true','-define:CONVERSATION_OFFLINE_TEST=true')
& ./.tools/odin/dist/odin.exe build daemon @flags -define:CONVERSATION_TEST_PC_VERSION=0.12.0 -subsystem:windows -out:build/pc/base-test.exe
if ($LASTEXITCODE) { throw 'Old test build failed' }
$test = ./scripts/test-pc-update.ps1 -BaseExecutable build/pc/base-test.exe -OfflineExecutable build/pc/Conversation-offline.exe -StageOnly
./scripts/test-pc-update-ui.ps1 -WorkDirectory $test.WorkDirectory
```

試験は毎回異なる鍵で目録に署名し、作業フォルダー内にある専用の更新元を使います。通常版は試験用の環境変数や鍵を受け付けません。
