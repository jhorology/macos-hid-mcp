import Foundation
import MCP

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// OpenAI 互換の Chat Completions API（Ollama、LM Studio、llama.cpp server、vLLM など）を呼ぶ。
struct ChatClient: Sendable {
  struct Reply: Sendable {
    let content: String
    let seconds: Double
    let completionTokens: Int?
  }

  struct Failure: Error, CustomStringConvertible { let description: String }

  let baseURL: URL
  let apiKey: String?
  let timeout: TimeInterval
  let maxTokens: Int?
  let jsonMode: Bool

  func complete(model: String, system: String, user: String) async throws -> Reply {
    var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
    request.httpMethod = "POST"
    request.timeoutInterval = timeout
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let apiKey, !apiKey.isEmpty {
      request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    }
    var body: [String: Value] = [
      "model": .string(model), "temperature": .int(0), "stream": .bool(false),
      "messages": [
        ["role": "system", "content": .string(system)], ["role": "user", "content": .string(user)],
      ],
    ]
    if let maxTokens { body["max_tokens"] = .int(maxTokens) }
    if jsonMode { body["response_format"] = ["type": "json_object"] }
    request.httpBody = try JSONEncoder().encode(Value.object(body))

    let start = Date()
    let (data, response) = try await URLSession.shared.data(for: request)
    let seconds = Date().timeIntervalSince(start)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
      throw Failure(
        description: "HTTP \(status): \(String(decoding: data.prefix(500), as: UTF8.self))"
      )
    }
    let json = try JSONDecoder().decode(Value.self, from: data)
    guard
      let message = json.objectValue?["choices"]?.arrayValue?.first?.objectValue?["message"]?
        .objectValue
    else {
      throw Failure(
        description: "Unexpected response: \(String(decoding: data.prefix(500), as: UTF8.self))"
      )
    }
    let content = message["content"]?.stringValue ?? ""
    let tokens = json.objectValue?["usage"]?.objectValue?["completion_tokens"]?.intValue
    return Reply(content: content, seconds: seconds, completionTokens: tokens)
  }
}

enum AnswerParser {
  /// 回答から JSON を取り出す。思考過程（<think>…</think>）やコードブロックで囲まれていてもよい。
  static func json(from answer: String) -> Value? {
    var text = answer
    while let open = text.range(of: "<think>"),
      let close = text.range(of: "</think>", range: open.upperBound..<text.endIndex)
    { text.removeSubrange(open.lowerBound..<close.upperBound) }
    var candidates: [String] = []
    // ```json ... ``` のコードブロック
    var search = text.startIndex
    while let fence = text.range(of: "```", range: search..<text.endIndex) {
      let afterFence =
        text[fence.upperBound...].firstIndex(of: "\n").map { text.index(after: $0) }
        ?? fence.upperBound
      guard let end = text.range(of: "```", range: afterFence..<text.endIndex) else { break }
      candidates.append(String(text[afterFence..<end.lowerBound]))
      search = end.upperBound
    }
    // 最初の { または [ から、対応する最後の閉じ括弧まで
    if let start = text.firstIndex(where: { $0 == "{" || $0 == "[" }) {
      let closing: Character = text[start] == "{" ? "}" : "]"
      if let end = text.lastIndex(of: closing), start < end {
        candidates.append(String(text[start...end]))
      }
    }
    candidates.append(text)
    for candidate in candidates {
      let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
      if let value = try? JSONDecoder().decode(Value.self, from: Data(trimmed.utf8)),
        value.objectValue != nil || value.arrayValue != nil
      {
        return value
      }
    }
    return nil
  }

  /// 整数として読む。小数点以下が 0 の数値や、"12"・"0x1f" といった文字列も受け付ける。
  static func int(_ value: Value?) -> Int64? {
    switch value {
    case .int(let number): return Int64(number)
    case .double(let number) where number.rounded() == number && abs(number) < 1e18:
      return Int64(number)
    case .string(let text):
      let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
      if trimmed.hasPrefix("0x") { return Int64(trimmed.dropFirst(2), radix: 16) }
      if trimmed.hasPrefix("-0x") { return Int64(trimmed.dropFirst(3), radix: 16).map { -$0 } }
      return Int64(trimmed)
    default: return nil
    }
  }
}
