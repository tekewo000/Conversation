# Conversation Windows ホスト

Windows x64 向け。Odin のホストが、[会話と記憶](session/README.md)、[ChatGPT 接続](provider/README.md)、[日本語の意味検索](rag/README.md)、GitHub 保存を実行する。一つの Windows アカウントでホストを起動し、引き継いだ人物ごとに独立した会話 DB を開く。

Android の「PC 接続」で接続し、人物ごとに「この人物を PC に引き継ぐ」を実行する。引き継いだ人物を Android で選ぶと、会話、記憶、人物設定、下書きと添付を PC から読み書きする。複数の人物を同じ PC へ移す場合は、それぞれの人物で引き継ぎを実行する。

## 配布と更新

別の PC に初めて導入するときは Setup.exe を使用します。インストール版の GUI は起動時と8時間ごとに PC 版の更新を確認します。タスクトレイからも確認と適用が可能です。[PC 版のビルド、更新試験、公開の手順](../docs/pc-update-release.md)

## Windows での準備

リポジトリのルートから PowerShell で実行する。Odin は既存の `.tools/odin/dist/odin.exe` か PATH 上のものを使う。LLVM の clang と llvm-lib が必要。初回は [SQLite3 Multiple Ciphers のリリース](https://github.com/utelle/SQLite3MultipleCiphers/releases/tag/v2.8.0)、ONNX Runtime、日本語モデルと語彙を取得し、固定した SHA-256 と照合する。

```powershell
./scripts/build-pc.ps1
$hostExe = (Resolve-Path ./build/pc/conversationd.exe).Path
& $hostExe --login
& $hostExe --pair
```

- `--login` は既定のブラウザーで Continue with ChatGPT を開く。利用枠を消費する推論は会話・記憶整理のときに発生する。
- `--pair` は端末接続用トークンを作成し、再実行すると同じ値を表示する。Android の接続設定に入力する。ログやチャットには貼らない。
- 既定の保存先は `%LOCALAPPDATA%\Conversation\Daemon`。別の保存先にする場合は全コマンドで同じ `--data DIR` を指定する。実行中のホストが同じ保存先を使用しているときは起動を拒否する。
- Windows のユーザー単位の DPAPI で認証情報、端末トークン、DB 鍵、移行の途中データと人物の復元キーを保護する。PC の DB には SQLite3MC の SQLCipher モードを使用する。人物の格納先は `people/<人物ID>`、移行途中は `incoming/<人物ID>`。Windows ユーザープロファイルを失う場合に備え、Android の原本と復元キーを保管する。

## 起動

通常は `build/pc/Conversation.exe` を開く。[画面の操作手順](START.md)に従いログイン、モデル選択、保存、ホスト起動を行う。トレイに格納して開始するには `Conversation.exe --tray` を使う。初回など起動準備が整っていない場合は設定画面を開く。どちらも同じ Odin アプリで、`conversationd.exe` は出力をコンソールから読めるビルド。両方を同時に起動する必要はない。

以下はコンソールからの起動方法。モデル設定が未保存の場合は現在のアカウントで利用できるモデル ID を指定する。記憶整理に別のモデルを使う場合は `--memory-model` を追加する。設定を画面から保存した後は保存した設定が優先され、モデル指定を省略できる。

```powershell
$model = Read-Host '会話用のモデルID'
& $hostExe --serve --model $model
```

既定では `127.0.0.1:48650` のみで待ち受ける。Tailscale を利用する場合はホストを停止してから次を実行する。Tailscale のアドレスは起動時に指定し、Odin 側では IPv4 の範囲とバインド成功を確認する。Tailscale 自体の起動や端末認可は OS 側で管理する。

```powershell
$ip = tailscale ip -4 | Select-Object -First 1
if (!$ip) { throw 'Tailscale IPv4 がありません' }
& $hostExe --serve --model $model --listen "${ip}:48650"
```

Android には `<PCのTailscale IPv4>:48650` を入力する。WebSocket のパスは `/v1`。通信は Tailscale の認可済み端末間で行い、外部へのポート転送は設定しない。Android と PC は端末トークンによる HMAC-SHA256 を相互に検証する。証明には接続先の IPv4 とポート、時刻付きの一回限りの値を含める。両端末の時計は時刻同期を有効にする。

コンソールで起動したホストは Ctrl+C、GUI ではトレイの「終了」で停止する。履歴 DB に未処理の記憶整理があれば次回起動時に再開する。実行中の返信が中断された場合は履歴確認後に `retry` で再開する。ベクトル索引はメモリ内で再構築し、準備中やモデルがない間は全文検索を使う。モデル類は EXE 隣の `assets` から読み込む。`--assets DIR` の指定先には実行 DLL も含まれるため信頼するディレクトリを指定する。

## ホスト全体のモデル設定

PC と Android の画面は、データディレクトリの `model-settings.json` をホスト経由で共有する。返信と記憶整理はモデル ID、Effort、Fast を別々に保持する。推論開始時にその用途の値をコピーし、処理中の変更は次のリクエストから使う。Effort が空なら reasoning の指定を省略し、Fast が有効なら `service_tier` に `priority` を指定する。GUI の最後の待受先は `listen-address.txt` に保存する。

相互認証済みの端末は人物を移行する前でも `settings_get` と `settings_set` を使える。定期確認ではキャッシュしたモデル一覧を返し、手動更新では `refresh_models: true` を指定する。保存には読み取り時の `revision` と `reply_model`、`reply_effort`、`reply_fast`、`memory_model`、`memory_effort`、`memory_fast` をすべて送る。先に別端末から保存された場合は `settings_conflict` を返して既存設定を保つ。

最後に Android で選んだ PC 上の人物を再起動時に開く。起動時に指定する場合は `--serve --model MODEL --person <人物ID>` を使用する。返信、記憶整理または索引処理中に別の人物へ切り替える場合は処理が終わってから再試行する。

## 引き継ぎと GitHub 保存

Android は転送を始める前に対象人物のローカル書き込みを停止する。PC は端末の履歴差分を元の順序で適用し、人物 ID、アーカイブカーソル、発言数、資料と添付の照合が通ったときにだけ、移行済みの人物を使える状態にする。回線が切れた場合は同じ設定で再開する。Android の移行取り消しは PC に未確定の移行が削除されたことを確認できたときに完了する。

元の GitHub 保存先、固定リポジトリ ID、ブランチ、HEAD と保存カーソルを人物と一緒に引き継ぐ。PC 版 0.12.2 以降は、[設定画面の「GitHub バックアップ」](START.md)で人物を選んで登録する。ホストの停止は不要。GitHub のトークンは PC だけで扱い、スマホからの登録・読み出しには対応しない。

コンソールから設定する場合だけホストを停止し、同じ `--data` を使う。PowerShell 7 では次のように入力できる。

```powershell
$person = Read-Host '引き継いだ人物ID'
(Read-Host 'GitHub personal access token' -MaskInput) | & $hostExe --github-token $person
& $hostExe --serve --model $model
```

トークンを設定した人物は PC が差分保存する。Android の GitHub 保存画面からも状態確認と実行を依頼できる。リポジトリや HEAD の照合で差異が見つかると、競合として停止する。保存先の変更を進めていた場合は移行状態を保持する。

## WebSocket の要求と応答

各要求を UTF-8 の JSON テキストで送る。発言本文は最大 64 KiB。接続は最大 4 本、進行中の返信は一つ。接続ごとに一つずつ要求を送り、90 秒以上アイドルで切断されたら履歴を取得し直す。

アプリの要求には `person_id` を含める。`profile_status` は未引き継ぎ・転送中・検証済み・有効化済みの状態を返す。`person_activate` で有効化済みの人物を選ぶ。アプリは `migration_begin`、`migration_chunk`、`migration_prepare`、`migration_commit` の順に移行し、確定前は `migration_abort` で取り消せる。差分とファイルの SHA-256 はマニフェストで固定し、分割片の同一オフセットへの再送は元のバイト列と照合する。

| 要求 | 応答 |
|---|---|
| `{"op":"status"}` | 発言総数、未返信の発言、返信中、整理中、モデル有効、索引構築中、整理エラー |
| `{"op":"history","after":0}` | 指定した発言位置より後の最大 80 発言。続きは返却された through を指定する。-1 は末尾 80 件 |
| `{"op":"send","after":0,"text":"こんにちは"}` | 保存済みの saved、本文差分の delta、返信保存済みの done。エラー時は error |
| `{"op":"retry","after":1}` | 未完了の末尾発言に対して再試行。発言は追加しない |
| `{"op":"recall","text":"雨の日"}` | 検索結果、出典、直近の文脈、記憶整理の進捗を含むスナップショット。外部推論なし |
| `memories`、`episode_children`、`profile_edit`、`note` | 記憶・階層の取得と人物設定・注釈の更新 |
| `draft_get`、`draft_put`、`asset_get`、`asset_put` | 下書きの読み書きと暗号化添付の分割転送 |
| `backup_status`、`backup_run` | PC の GitHub 保存状態と実行依頼 |

送信イベントは `event`、`id`、`text` の 3 フィールド。送信位置が古い場合や返信中は `resync` を返す。未完了の発言がある状態で新たな発言を送ると `retry_required` を返す。切断後に送信を繰り返す前に履歴を確認する。返信生成中でも別接続で状態と履歴を取得できる。AI からの内部状態はクライアントの返信本文に含めない。

現在の発言の画像、PDF、UTF-8 テキストは PC 上で復号と内容の照合を行って推論に渡す。一度に 4 件まで。PDF は 4 MiB、テキストは 256 KiB、画像は 25 MiB が上限で、推論に使う添付全体は符号化後 12 MiB 以内。動画の原本は引き継ぎ・表示・バックアップに含まれる。PC ホストは動画の推論入力を受け付けない。専用の試験クライアントは人物の選択前に限り従来の Bearer 認証と人物指定なしの要求を使用できる。

## テスト

```powershell
./scripts/test-pc.ps1
./scripts/test-core.ps1
```

PC テストは通常版と、AI の応答だけを固定する試験版を別々にビルドする。試験版はループバック専用で、外部の推論・実アカウントには接続しない。合成データによるテストにはモデル、語彙と実行ライブラリを使用する。初回の取得にはネットワーク接続が必要。
