# PC の Continue with ChatGPT 接続

Odin の Windows 用プロバイダー。Android 版と同じ OpenAI の動的 OAuth クライアント登録を使う。サインイン時は Windows の既定ブラウザーを開き、127.0.0.1 の一時リスナーで認証結果を受け取る。PKCE と state を照合し、ID トークンは OpenAI の公開鍵で署名を検証する。

認証情報、アカウント識別子、有効期限はデータディレクトリの `chatgpt-session.dpapi` に保存する。復号には同じ Windows ユーザーが必要。新規サインインとトークン更新は同じプロセス間ロックで直列化し、暗号化した保存ファイルはアトミックに置き換える。ロックのための `chatgpt-session.lock` は認証情報を含まない。

- `login(directory)` はサインインを開始する。エラーなしの場合は空文字列を返す。
- `ready(directory)` は保存済みの認証情報とプラン利用スコープをオフラインで確認する。有効期限が近いアクセストークンは、次のリクエストで更新する。
- `request(directory, model, instructions, input_json, on_delta, data)` は受け取ったモデル名と入力配列で Responses API を呼ぶ。確定したテキストを返し、途中のテキストを呼び出し元と同じスレッドで通知する。コールバックの文字列は呼び出し中だけ有効。成功時の返り値は呼び出し側で `delete` する。エラーは固定文字列で返す。
- `protect_data` と `unprotect_data` は Windows ユーザー単位の保護と復号に使う。成功時のバイト列は呼び出し側が解放する。

リポジトリのルートからローカル検証を実行する。

```powershell
.tools/odin/dist/odin.exe test daemon/provider -out:$env:TEMP/conversation-provider-tests.exe -vet -strict-style
```

検証にはローカルの認証コールバック、テスト用 RSA 公開鍵、DPAPI による保存と置き換え、API 用 JSON、分割された SSE、完了イベントの確認を含む。ChatGPT アカウントや外部 API への通信は不要。
