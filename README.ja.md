# macos-hid-mcp

[English](README.md) | 日本語

macOS に接続された HID デバイスを、Model Context Protocol（MCP）経由で AI から調べるためのローカル MCP サーバーです。

HID デバイス用のライブラリやドライバーを開発するときは、「Report Descriptor を読む → 実機を操作する → 届いたバイト列を見比べる」という作業を何度も繰り返します。この MCP サーバーを使うと、その繰り返しを AI が自分で進められます。たとえば AI が「ダイヤルを右に回してください」と頼んでから `capture_input` を呼び、届いたレポートを Descriptor に沿ってデコードした値で確認できます。

`IOHIDManager` / `IOHIDDevice` を直接使うので、外部の HID ライブラリは要りません。接続方式は標準入出力（stdio）に対応しています。

## 動作環境

- macOS 15 以降
- Swift 6.2.3 以降
- Swift Package Manager
- stdio 接続に対応した MCP クライアント

## ビルドとインストール

```sh
./install.sh
```

リリースビルドと `strip` を行い、`~/.local/bin/macos-hid-mcp` にインストールします。インストール先は `INSTALL_DIR` で変更できます。開発中は `swift run macos-hid-mcp` でも起動できます。

## 起動オプション

| オプション | 説明 |
| --- | --- |
| `--allow-write` | `write_feature_report` / `write_output_report` を有効にする。指定しない場合、この2つのツールは登録されず、AI からは見えない |

デバイスへの書き込みはデバイスの状態を変えるので、既定では無効です。

## MCP クライアントの設定

### Claude Code

```sh
claude mcp add macos-hid-mcp -- "$HOME/.local/bin/macos-hid-mcp"
# 書き込みも許可する場合
claude mcp add macos-hid-mcp -- "$HOME/.local/bin/macos-hid-mcp" --allow-write
```

### Codex CLI

```toml
[mcp_servers.macos-hid-mcp]
command = "/Users/yourname/.local/bin/macos-hid-mcp"
args = []  # 書き込みも許可する場合は ["--allow-write"]
```

### Claude Desktop

`~/Library/Application Support/Claude/claude_desktop_config.json`:

```json
{
  "mcpServers": {
    "macos-hid-mcp": {
      "command": "/Users/yourname/.local/bin/macos-hid-mcp",
      "args": []
    }
  }
}
```

## macOS の権限

Input Report を読むには、多くのデバイスで **入力監視（Input Monitoring）** の許可が必要です。許可を求められるのはこの MCP サーバーではなく、サーバーを起動したアプリ（Terminal、iTerm、Claude Desktop など）です。

「システム設定」>「プライバシーとセキュリティ」>「入力監視」でそのアプリを許可し、アプリを再起動してください。権限がないときに `IOHIDDeviceOpen` などが返す `kIOReturnNotPermitted` は、この手順を説明するツールエラーとして返します。

## 安全のための制限

- **キーボードとキーパッドは読み書きできません**。Generic Desktop / Keyboard（`0x01`/`0x06`）と Keypad（`0x01`/`0x07`）の Usage を持つデバイスは、`list_devices` に `blocked_reason` 付きで表示されますが、`read_feature_report`、`capture_input`、書き込み系のツールはエラーになります。このサーバーがキーロガーとして使われないようにするためです。Descriptor は読めます。
- **書き込み系のツールは `--allow-write` を付けたときだけ使えます**。
- `capture_input` の待ち時間は最大 60 秒、記録時間は最大 30 秒です。MCP クライアントのツールタイムアウトに引っかからないよう、サーバー側で上限を決めています。

## MCP ツール

### `list_devices`

接続中の HID デバイスを一覧取得します。

| 引数 | 型 | 説明 |
| --- | --- | --- |
| `vendor_id` | integer | Vendor ID で絞り込む |
| `product_id` | integer | Product ID で絞り込む |
| `usage_page` | integer | Usage Page で絞り込む（デバイスが持つ Usage のいずれかに一致すればよい） |
| `usage` | integer | Usage で絞り込む |

各デバイスには `device_id`（IORegistry の Entry ID）、`vendor_id`、`product_id`、`product`、`transport`、`primary_usage`、`usages`、`max_*_report_size` が入っています。`device_id` はデバイスを接続し直すと変わります。

参考までに、Surface Dial は VID `0x045E` / PID `0x091B` で、`Generic Desktop:System Multi-Axis Controller`（`0x01`/`0x0E`）として見えます。

### `get_descriptor`

Report Descriptor の生データ（`raw_hex`）と、パースしたレイアウト表（`reports`）を返します。

| 引数 | 型 | 必須 | 説明 |
| --- | --- | --- | --- |
| `device_id` | integer | はい | `list_devices` の `device_id` |
| `include_raw` | boolean | いいえ | 生データを含めるか（既定 `true`） |

`reports` には、レポートの種類（input / output / feature）と Report ID ごとに、各フィールドの `bit_offset`（Report ID のバイトは含まない）、`report_size`、`report_count`、`flags`（`Data,Var,Rel` など）、論理値の範囲、Usage、Collection の階層が入っています。

### `read_feature_report`

指定した Report ID の Feature Report の現在値を読み、Descriptor に沿ってデコードします。

| 引数 | 型 | 必須 | 説明 |
| --- | --- | --- | --- |
| `device_id` | integer | はい | デバイス |
| `report_id` | integer | はい | Report ID（Descriptor が Report ID を使わない場合は 0） |

戻り値の例（Surface Dial の Report ID 1）:

```json
{
  "hex": "01 24 00 00 01 05 50 00",
  "length": 8,
  "report_id": 1,
  "values": {
    "Generic Desktop:Resolution Multiplier": 36,
    "Haptics:Auto Trigger": 1,
    "Haptics:Repeat Count": 0,
    "Haptics:Retrigger Period": 80,
    "Haptics:Waveform Cutoff Time": 5
  }
}
```

### `capture_input`

Input Report を記録します。最初のレポートが届くまで `wait_for_first_ms` だけ待ち、届いた時点から `duration_ms` が経つか、`max_packets` 件に達するまで記録します。ユーザーが操作を始めるのが遅れても、取りこぼしません。

| 引数 | 型 | 既定値 | 説明 |
| --- | --- | --- | --- |
| `device_id` | integer | （必須） | デバイス |
| `wait_for_first_ms` | integer | 10000 | 最初のレポートを待つ時間（最大 60000） |
| `duration_ms` | integer | 3000 | 最初のレポートからの記録時間（最大 30000） |
| `max_packets` | integer | 100 | 返すパケットの上限（まとめた後の件数、最大 1000） |
| `include_raw` | boolean | false | 各レポートを 16 進でも返す |
| `changes_only` | boolean | false | 直前のレポートから変わった値と、0 以外の相対値だけを返す |

連続して届いた同じ内容のレポートは 1 件にまとめ、`repeat` に件数を入れます。戻り値の例:

```json
{
  "packet_count": 2,
  "packets": [
    { "t_ms": 0, "report_id": 1, "repeat": 3, "values": { "Button:1": 0, "Digitizer:Touch": 0, "Generic Desktop:Dial": 2 } },
    { "t_ms": 40, "report_id": 1, "values": { "Button:1": 1, "Digitizer:Touch": 0, "Generic Desktop:Dial": 0 } }
  ],
  "raw_packet_count": 4,
  "started": true,
  "truncated": false
}
```

1件も届かなかった場合は `"started": false` と、考えられる原因を書いた `note` を返します。同じ Usage 名のフィールドが複数あるときは、`"Haptics:Waveform List > Ordinal:3"` のように Collection 名を前に付けて区別します。

### `write_feature_report` / `write_output_report`（`--allow-write` のときのみ）

| 引数 | 型 | 必須 | 説明 |
| --- | --- | --- | --- |
| `device_id` | integer | はい | デバイス |
| `report_id` | integer | はい | Report ID |
| `data_hex` | string | はい | Report ID を除いたデータ（例: `"01 ff 00"`、`"0x01,0xff"`） |

Report ID が 0 以外のときは、サーバーが先頭に Report ID のバイトを付けて送ります。

## 動作確認用のプロンプト

| 確認内容 | プロンプト例 |
| --- | --- |
| デバイス一覧 | macos-hid-mcp でつながっている HID デバイスを一覧表示して |
| Descriptor | Surface Dial の Report Descriptor を読んで、Input Report の各ビットの意味を表にして |
| 入力の観測 | Surface Dial の `capture_input` を呼んで。呼ぶ前に、右に回すよう私に伝えて |
| Feature の確認 | Surface Dial の Feature Report をすべて読んで、ハプティクス関係の現在値を説明して |

## モデルの評価（`descriptor-eval`）

`descriptor-eval` は、LLM が HID Report Descriptor をどこまで理解できるかを、使い方ごとに分けて採点するツールです。用途に合わせてモデルを選ぶために使えます。オープンウェイトのモデルを想定していますが、OpenAI 互換の API（Ollama、LM Studio、llama.cpp server、vLLM など）なら何でも使えます。

正解はこのリポジトリのパーサーとデコーダーから求め、問題はシードから生成します。正解を手で書く必要はありません。

### 評価する用途

| タスク | 想定する使い方 | モデルに渡すもの | 答えさせるもの |
| --- | --- | --- | --- |
| `layout` | MCP を使わず、Descriptor の hex をチャットに貼る | Descriptor の hex | すべての Main item の種類・Report ID・ビットオフセット・サイズ・個数・フラグ・論理値の範囲・Usage |
| `decode` | ライブラリを書くときなどに、レポートのバイト列を手で確かめる | `get_descriptor` の表と、1件のレポートのバイト列 | すべての要素の値 |
| `interpret` | MCP 経由の普段の使い方 | `capture_input` の結果 | 数値で答える3つの質問（repeat を含めた合計、ある値が最初に現れる時刻、最大値） |

いちばん難しいのは `layout` です。Item の状態の管理とビットオフセットの積み上げを、モデル自身がしなければなりません。MCP 経由ならその部分はサーバーが受け持つので、MCP での使い方には `decode` と `interpret` の結果のほうが重要です。

組み込みの Descriptor（`--list` で確認できます）は、`boot-mouse`、`boot-keyboard`、`gamepad`、`radial-controller`、`consumer-feature`、`surface-dial`（Surface Dial の実機の 488 バイト）です。`decode` と `interpret` は Descriptor ごとに `--cases` 問（既定 3）を作るので、既定では全部で 39 問になります（`consumer-feature` には Variable の Input フィールドがないので、`interpret` の問題はありません）。

### 実行方法

```sh
# Ollama（既定の接続先は http://localhost:11434/v1）。2つのモデルを比べる
swift run -c release descriptor-eval -m qwen3:8b -m gemma3:12b --verbose

# LM Studio で MCP に関係するタスクだけを評価し、プロンプトと回答をすべて保存する
swift run -c release descriptor-eval --base-url http://localhost:1234/v1 -m my-model \
  --tasks decode,interpret --output results.json

# 自分のデバイスで試す。get_descriptor の raw_hex をファイルに保存して渡す
swift run -c release descriptor-eval -m qwen3:8b --descriptor-file my-device.hex

# プロンプトを確認する。組み込みの "oracle" モデル（常に 100%）で採点の仕組みを確かめる
swift run descriptor-eval --show-prompt surface-dial/decode/0
swift run descriptor-eval -m oracle
```

結果には、タスクごとの平均点、JSON を取り出せなかった回答の数（`unparsed`）、合計時間が表示され、その後に Descriptor ごとの内訳が続きます。

```text
$ swift run descriptor-eval -m oracle
Overall                     layout    decode interpret  unparsed      time
oracle                      100.0%    100.0%    100.0%         0        0s

By descriptor: oracle
  boot-mouse                100.0%    100.0%    100.0%
  ...
  consumer-feature          100.0%    100.0%         -
  surface-dial              100.0%    100.0%    100.0%
```

### 結果の目安

2026-12-25 に既定の設定（シード 1、39 問）で、各モデル 1 回ずつ測った結果です。厳密なベンチマークではなく、目安として見てください。

| モデル | 量子化 | `layout` | `decode` | `interpret` | 時間（39 問） |
| --- | --- | --- | --- | --- | --- |
| NemoChonk-Nano-95B-A7B | EXL3 3.12 bpw | 91.7% | 100% | 100% | 499 秒 |
| Qwen4-35B-A3B | EXL3 5.13 bpw | 76.6% | 100% | 100% | 180 秒 |

- MCP 経由の使い方（`decode` と `interpret`）なら、どちらのモデルも十分に使えます。
- 差が出たのは、MCP を使わずに生の hex をパースする `layout` です。NemoChonk は Surface Dial の 488 バイトの Descriptor を一つも間違えずにパースしました。間違えたのは、Feature（`0xB1`）を Output と取り違えた 1 か所だけです。Qwen4 は 16 進と 10 進をよく取り違えました。たとえば Report Count の `0x10` を 10 と読み、Usage の `0x37`（Dial）を 7 と読んでいます。取り違えた箇所より後ろのビットオフセットは、すべてずれていました。ゲームパッドでは、4 つのフィールドのうち完全に正しかったものは 0 でした。
- Qwen4 のほうが約 2.8 倍速く終わりました。差の大部分は、NemoChonk が長い `layout` の問題に数分ずつかけたことによるものです。

### 採点方法

- `layout`：予測したフィールドを、種類・Report ID・ビットオフセットで正解と対応付け、属性ごとに採点します。Usage は集合として比べます。余計なフィールドを出すと分母が増えるので、点が下がります。
- `decode`：正しく答えた要素の値の割合です。Report ID も1つの値として数えます。
- `interpret`：3問のうち正解した割合です。
- 回答に `<think>…</think>`、```` ```json ```` のコードブロック、前後の説明文が含まれていてもかまいません。最初に見つかった JSON を使います。`"0x1f"` のような文字列で書かれた数値も受け付けます。

### 注意

- 点数が大きな数の計算力ではなく HID の理解を表すよう、生成する値を現実的な範囲に寄せています。幅の広いフィールドは 16 ビット程度の範囲に収め、相対値のフィールド（ダイヤルなど）は 1 回のレポートで -3〜3 だけ動かします。`interpret` では、ほかに候補がないときを除いて、ベンダー定義のフィールドについては質問しません。
- リクエストは `temperature: 0` で送ります。`--seed` が同じなら問題も同じです。
- 最も長いプロンプト（`surface-dial/decode`）は約 12 KB、4〜5k トークン程度です。Ollama では、`OLLAMA_CONTEXT_LENGTH=16384 ollama serve` のように起動して、コンテキスト長を十分に取ってください。足りないとプロンプトが切れて、モデルの能力とは関係なく点が下がります。
- 思考するモデルは、1問に数分かかることがあります。必要なら `--timeout`（既定 600 秒）を延ばしてください。
- MCP のツールをうまく使えるか（`capture_input` を呼ぶ前にユーザーに操作を頼めるか、など）は測っていません。そこは MCP クライアントで試してください。

## ログ

ログは標準エラー出力と `~/Library/Logs/macos-hid-mcp/server.log` に出力されます。標準出力は MCP の JSON-RPC メッセージに使います。

## 開発

```sh
swift build
swift test
swift format --in-place --recursive Sources Tests
swift format lint --recursive Sources Tests
```

### ソース構成

| ファイル | 役割 |
| --- | --- |
| `Sources/macos-hid-mcp/main.swift` | サーバーの起動、起動オプション、ログ設定 |
| `Sources/macos-hid-mcp/HIDTools.swift` | ツールの登録、引数の検証、レスポンスの生成 |
| `Sources/macos-hid-mcp/HIDService.swift` | IOKit（IOHIDManager / IOHIDDevice）を使う実装、Input Report の記録 |
| `Sources/macos-hid-mcp/HIDModels.swift` | デバイス情報などの型、エラー、キーボードを拒否する判定 |
| `Sources/HIDFormat/ToolOutput.swift` | ツールの出力（JSON）の組み立て（`descriptor-eval` と共有） |
| `Sources/HIDDescriptor/ReportDescriptor.swift` | Report Descriptor のパーサー（IOKit に依存しない） |
| `Sources/HIDDescriptor/ReportDecoder.swift` | レポートのバイト列をフィールドの値に変換する |
| `Sources/HIDDescriptor/UsageNames.swift` | HID Usage Tables の一部（表示名） |
| `Sources/descriptor-eval/` | モデルの評価ツール（問題の生成、採点、API クライアント、組み込みの Descriptor） |
| `Sources/Utilities/SimpleFileLogHandler.swift` | swift-log 用のファイルログハンドラー |

`HIDDescriptor` は IOKit に依存しないので、実機なしでテストできます。ツールのテストでは `HIDProviding` のモックを使っています。

## 未対応・今後の課題

- Report Descriptor の Designator / String / Delimiter の各 Item と、Long Item（読み飛ばしています）
- 32 ビットを超えるフィールドのデコード
- 拡張 Usage を値に持つフィールド（例: `Auto Trigger Associated Control` の `0x00010037`）を Usage 名として表示すること
- Usage 名の表は一部の Page だけです。表にない Usage は `Page:0xXXXX` の形で表示します
