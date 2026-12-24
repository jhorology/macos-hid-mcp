# macos-hid-mcp

English | [日本語](README.ja.md)

A local Model Context Protocol (MCP) server that lets AI inspect HID devices connected to a Mac.

When you develop a library or driver for an HID device, you keep repeating the same loop: read the report descriptor, operate the device, and compare the bytes that arrive. With this MCP server, the AI can run that loop itself. For example, it can ask you to "rotate the dial to the right", call `capture_input`, and read the incoming reports as field values decoded with the report descriptor.

It uses `IOHIDManager` / `IOHIDDevice` directly, so no external HID library is needed. It communicates over standard input/output (stdio).

## Requirements

- macOS 15 or later
- Swift 6.2.3 or later
- Swift Package Manager
- An MCP client that supports stdio servers

## Build and install

```sh
./install.sh
```

This builds a release binary, strips it, and installs it to `~/.local/bin/macos-hid-mcp`. Set `INSTALL_DIR` to install somewhere else. During development you can also start the server with `swift run macos-hid-mcp`.

## Command-line options

| Option | Description |
| --- | --- |
| `--allow-write` | Enables `write_feature_report` and `write_output_report`. Without it, these two tools are not registered and the AI cannot see them. |

Writing to a device changes its state, so it is disabled by default.

## MCP client configuration

### Claude Code

```sh
claude mcp add macos-hid-mcp -- "$HOME/.local/bin/macos-hid-mcp"
# To allow writes as well
claude mcp add macos-hid-mcp -- "$HOME/.local/bin/macos-hid-mcp" --allow-write
```

### Codex CLI

```toml
[mcp_servers.macos-hid-mcp]
command = "/Users/yourname/.local/bin/macos-hid-mcp"
args = []  # ["--allow-write"] to allow writes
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

## macOS permissions

Reading input reports from many devices requires **Input Monitoring** permission. macOS asks for it on behalf of the app that launched the server (Terminal, iTerm, Claude Desktop, and so on), not the MCP server itself.

Allow that app in System Settings > Privacy & Security > Input Monitoring, then restart the app. If `IOHIDDeviceOpen` or another call returns `kIOReturnNotPermitted`, the server returns a tool error that explains these steps.

## Safety limits

- **Keyboards and keypads cannot be read or written.** Devices with the Generic Desktop / Keyboard (`0x01`/`0x06`) or Keypad (`0x01`/`0x07`) usage appear in `list_devices` with a `blocked_reason`, but `read_feature_report`, `capture_input`, and the write tools return an error for them. This keeps the server from being used as a keylogger. Their descriptors can still be read.
- **The write tools are available only with `--allow-write`.**
- `capture_input` waits at most 60 seconds for the first report and records for at most 30 seconds. The server enforces these limits so that calls stay within MCP client tool timeouts.

## MCP tools

### `list_devices`

Lists connected HID devices.

| Argument | Type | Description |
| --- | --- | --- |
| `vendor_id` | integer | Filter by vendor ID |
| `product_id` | integer | Filter by product ID |
| `usage_page` | integer | Filter by usage page (matches if any of the device's usages match) |
| `usage` | integer | Filter by usage |

Each device includes `device_id` (its IORegistry entry ID), `vendor_id`, `product_id`, `product`, `transport`, `primary_usage`, `usages`, and `max_*_report_size`. The `device_id` changes when the device reconnects.

For reference, the Surface Dial appears with VID `0x045E` / PID `0x091B` as `Generic Desktop:System Multi-Axis Controller` (`0x01`/`0x0E`).

### `get_descriptor`

Returns the raw report descriptor (`raw_hex`) and a parsed layout table (`reports`).

| Argument | Type | Required | Description |
| --- | --- | --- | --- |
| `device_id` | integer | Yes | `device_id` from `list_devices` |
| `include_raw` | boolean | No | Include the raw descriptor (default `true`) |

For each report type (input / output / feature) and report ID, `reports` lists every field with its `bit_offset` (excluding the report ID byte), `report_size`, `report_count`, `flags` (such as `Data,Var,Rel`), logical range, usages, and collection path.

### `read_feature_report`

Reads the current value of a feature report and decodes it with the descriptor.

| Argument | Type | Required | Description |
| --- | --- | --- | --- |
| `device_id` | integer | Yes | Device |
| `report_id` | integer | Yes | Report ID (0 if the descriptor does not use report IDs) |

Example result (Surface Dial, report ID 1):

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

Records input reports. It waits up to `wait_for_first_ms` for the first report, then records until `duration_ms` has passed since that report or `max_packets` is reached. Nothing is missed if the user is slow to start operating the device.

| Argument | Type | Default | Description |
| --- | --- | --- | --- |
| `device_id` | integer | (required) | Device |
| `wait_for_first_ms` | integer | 10000 | How long to wait for the first report (max 60000) |
| `duration_ms` | integer | 3000 | Recording time after the first report (max 30000) |
| `max_packets` | integer | 100 | Maximum packets to return, counted after merging (max 1000) |
| `include_raw` | boolean | false | Also return each report as hex |
| `changes_only` | boolean | false | Return only values that changed from the previous report, plus non-zero relative values |

Identical consecutive reports are merged into one entry, with the count in `repeat`. Example result:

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

If no report arrives, the result has `"started": false` and a `note` with likely causes. When several fields share a usage name, the collection name is prefixed to tell them apart, as in `"Haptics:Waveform List > Ordinal:3"`.

### `write_feature_report` / `write_output_report` (only with `--allow-write`)

| Argument | Type | Required | Description |
| --- | --- | --- | --- |
| `device_id` | integer | Yes | Device |
| `report_id` | integer | Yes | Report ID |
| `data_hex` | string | Yes | Payload without the report ID byte (for example `"01 ff 00"` or `"0x01,0xff"`) |

When the report ID is not 0, the server prepends the report ID byte before sending.

## Example prompts

| What to check | Example prompt |
| --- | --- |
| Device list | List the HID devices connected through macos-hid-mcp. |
| Descriptor | Read the Surface Dial's report descriptor and make a table of what each bit of its input report means. |
| Input capture | Call `capture_input` on the Surface Dial. Before calling it, tell me to rotate the dial to the right. |
| Feature reports | Read all of the Surface Dial's feature reports and explain the current haptics settings. |

## Evaluating models (`descriptor-eval`)

`descriptor-eval` scores how well an LLM understands HID report descriptors, separately for each way you might use it, so you can pick a model per use case. It is aimed at open-weight models, but works with any OpenAI-compatible endpoint (Ollama, LM Studio, llama.cpp server, vLLM, and so on).

The correct answers come from this repository's parser and decoder, and the cases are generated from a seed, so nobody has to write answers by hand.

### Tasks

| Task | Use case | What the model gets | What it must answer |
| --- | --- | --- | --- |
| `layout` | Pasting a raw descriptor into a chat without MCP | Descriptor hex | Every main item: type, report ID, bit offset, size, count, flags, logical range, usages |
| `decode` | Checking report bytes by hand, for example while writing a library | The `get_descriptor` table plus one report's bytes | The value of every element |
| `interpret` | Normal use through MCP | A `capture_input` result | Three numeric questions: a sum counting repeats, when a value first appears, and a maximum |

`layout` is the hardest: the model has to track item state and accumulate bit offsets itself. With MCP, the server does that work, so `decode` and `interpret` matter more for MCP use.

Built-in descriptors (`--list`): `boot-mouse`, `boot-keyboard`, `gamepad`, `radial-controller`, `consumer-feature`, and `surface-dial` (a real 488-byte Surface Dial descriptor). `decode` and `interpret` generate `--cases` cases per descriptor (default 3), so the default run has 39 cases (`consumer-feature` has no variable input field, so it has no `interpret` cases).

### Running it

```sh
# Ollama (default base URL http://localhost:11434/v1); compare two models
swift run -c release descriptor-eval -m qwen3:8b -m gemma3:12b --verbose

# LM Studio, only the MCP-related tasks, saving every prompt and answer
swift run -c release descriptor-eval --base-url http://localhost:1234/v1 -m my-model \
  --tasks decode,interpret --output results.json

# Your own device: save raw_hex from get_descriptor to a file
swift run -c release descriptor-eval -m qwen3:8b --descriptor-file my-device.hex

# Look at a prompt, or check the harness with the built-in "oracle" model (always 100%)
swift run descriptor-eval --show-prompt surface-dial/decode/0
swift run descriptor-eval -m oracle
```

The summary shows the average score per task, the number of answers with no JSON in them (`unparsed`), and the total time, followed by a per-descriptor breakdown:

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

### Reference results

Measured on 2026-12-25 with the default settings (seed 1, 39 cases), one run per model. Treat these as a rough guide, not a benchmark.

| Model | Quantization | `layout` | `decode` | `interpret` | Time (39 cases) |
| --- | --- | --- | --- | --- | --- |
| NemoChonk-Nano-95B-A7B | EXL3 3.12 bpw | 91.7% | 100% | 100% | 499 s |
| Qwen4-35B-A3B | EXL3 5.13 bpw | 76.6% | 100% | 100% | 180 s |

- Both models are fully usable through MCP (`decode` and `interpret`).
- They differ on `layout` (parsing raw hex without MCP). NemoChonk parsed the whole 488-byte Surface Dial descriptor without a single mistake. Its only miss was taking a Feature item (`0xB1`) for an Output item. Qwen4 often confused hex and decimal, for example reading Report Count `0x10` as 10 and Usage `0x37` (Dial) as 7, and the bit offsets after such a mistake were all off. It got 0 of the gamepad's 4 fields exactly right.
- Qwen4 was about 2.8 times faster, mostly because NemoChonk spent minutes on the long `layout` cases.

### Scoring

- `layout`: predicted fields are matched to the real ones by type, report ID, and bit offset. Each matched field is scored per attribute, and usages are compared as sets. Extra fields increase the denominator, so they lower the score.
- `decode`: the fraction of correct element values, with the report ID counted as one more value.
- `interpret`: the fraction of the three answers that are correct.
- An answer may contain `<think>…</think>`, a ```` ```json ```` block, or surrounding prose; the first JSON value found is used. Numbers given as strings like `"0x1f"` are accepted.

### Notes

- Generated values are kept realistic so that the score reflects HID understanding rather than big-number arithmetic: wide fields stay within a 16-bit window, relative fields (such as a dial) move -3 to 3 per report, and `interpret` asks about vendor-defined fields only when nothing else is available.
- Requests use `temperature: 0`. The cases are the same for the same `--seed`.
- The longest prompt (`surface-dial/decode`) is about 12 KB, around 4–5k tokens. With Ollama, make sure the context length is large enough, for example by starting the server with `OLLAMA_CONTEXT_LENGTH=16384 ollama serve`. Otherwise the prompt is cut off and the score drops for reasons unrelated to the model.
- Thinking models can take minutes per case. Raise `--timeout` (default 600 seconds) if needed.
- Whether a model uses the MCP tools well (for example, asking the user to operate the device before calling `capture_input`) is not measured. Try that in an MCP client.

## Logs

Logs go to standard error and to `~/Library/Logs/macos-hid-mcp/server.log`. Standard output carries the MCP JSON-RPC messages.

## Development

```sh
swift build
swift test
swift format --in-place --recursive Sources Tests
swift format lint --recursive Sources Tests
```

### Source layout

| File | Role |
| --- | --- |
| `Sources/macos-hid-mcp/main.swift` | Server startup, command-line options, logging setup |
| `Sources/macos-hid-mcp/HIDTools.swift` | Tool registration, argument validation, response building |
| `Sources/macos-hid-mcp/HIDService.swift` | IOKit (IOHIDManager / IOHIDDevice) implementation and input report recording |
| `Sources/macos-hid-mcp/HIDModels.swift` | Device info types, errors, keyboard blocking |
| `Sources/HIDFormat/ToolOutput.swift` | Builds the tools' JSON output (shared with `descriptor-eval`) |
| `Sources/HIDDescriptor/ReportDescriptor.swift` | Report descriptor parser (no IOKit dependency) |
| `Sources/HIDDescriptor/ReportDecoder.swift` | Converts report bytes into field values |
| `Sources/HIDDescriptor/UsageNames.swift` | A subset of the HID Usage Tables (display names) |
| `Sources/descriptor-eval/` | The model evaluation tool: case generation, scoring, API client, built-in descriptors |
| `Sources/Utilities/SimpleFileLogHandler.swift` | File log handler for swift-log |

`HIDDescriptor` does not depend on IOKit, so it can be tested without hardware. The tool tests use a mock of `HIDProviding`.

## Not yet supported

- Designator, String, and Delimiter items, and long items (skipped) in report descriptors
- Decoding fields wider than 32 bits
- Showing usage names for fields whose values are extended usages (for example `0x00010037` in `Auto Trigger Associated Control`)
- The usage name table covers only some pages. Usages not in the table appear as `Page:0xXXXX`.
