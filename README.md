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
| `Sources/macos-hid-mcp/HIDModels.swift` | Device info and capture result types, errors, keyboard blocking |
| `Sources/HIDDescriptor/ReportDescriptor.swift` | Report descriptor parser (no IOKit dependency) |
| `Sources/HIDDescriptor/ReportDecoder.swift` | Converts report bytes into field values |
| `Sources/HIDDescriptor/UsageNames.swift` | A subset of the HID Usage Tables (display names) |
| `Sources/Utilities/SimpleFileLogHandler.swift` | File log handler for swift-log |

`HIDDescriptor` does not depend on IOKit, so it can be tested without hardware. The tool tests use a mock of `HIDProviding`.

## Not yet supported

- Designator, String, and Delimiter items, and long items (skipped) in report descriptors
- Decoding fields wider than 32 bits
- Showing usage names for fields whose values are extended usages (for example `0x00010037` in `Auto Trigger Associated Control`)
- The usage name table covers only some pages. Usages not in the table appear as `Page:0xXXXX`.
