import ArgumentParser
import Foundation
import HIDFormat
import MCP

@main struct DescriptorEval: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "descriptor-eval",
    abstract: "Score how well LLMs understand HID report descriptors, per use case.",
    discussion: """
      Tasks:
        layout     \(EvalTask.layout.summary)
        decode     \(EvalTask.decode.summary)
        interpret  \(EvalTask.interpret.summary)

      Ground truth comes from this repository's parser and decoder, so no hand-written \
      answers are needed. Any OpenAI-compatible endpoint works (Ollama, LM Studio, llama.cpp, \
      vLLM, ...). The model name "oracle" answers correctly without a network call, to check \
      the harness itself.
      """
  )

  @Option(name: [.short, .long], help: "Model to evaluate. Repeat to compare several models.")
  var model: [String] = []

  @Option(help: "OpenAI-compatible API base URL.") var baseURL = "http://localhost:11434/v1"

  @Option(help: "API key. Defaults to the OPENAI_API_KEY environment variable.") var apiKey: String?

  @Option(help: "Comma-separated tasks: layout, decode, interpret.") var tasks = EvalTask.allCases
    .map(\.rawValue).joined(separator: ",")

  @Option(help: "Comma-separated built-in descriptors to use (default: all). See --list.")
  var descriptors: String?

  @Option(
    help: ArgumentHelp(
      "A text file with descriptor hex bytes, such as raw_hex from get_descriptor. Repeatable.",
      valueName: "path"
    )
  ) var descriptorFile: [String] = []

  @Option(help: "Cases per descriptor for the decode and interpret tasks.") var cases = 3

  @Option(help: "Random seed. The same seed produces the same cases.") var seed: UInt64 = 1

  @Option(help: "Request timeout in seconds.") var timeout: Double = 600

  @Option(help: "max_tokens for each request.") var maxTokens: Int?

  @Flag(help: "Send response_format: json_object (not every server supports it).") var jsonMode =
    false

  @Option(help: "Write every prompt, answer and score to this JSON file.") var output: String?

  @Flag(help: "Print a line per case.") var verbose = false

  @Flag(help: "List the built-in descriptors and exit.") var list = false

  @Option(help: "Print the prompt of the case with this id (e.g. surface-dial/decode/0) and exit.")
  var showPrompt: String?

  func run() async throws {
    if list {
      for fixture in builtinFixtures {
        print(
          "\(fixture.name.padding(toLength: 20, withPad: " ", startingAt: 0)) \(fixture.summary)"
        )
      }
      return
    }

    let selectedTasks = try tasks.split(separator: ",").map { name in
      guard let task = EvalTask(rawValue: name.trimmingCharacters(in: .whitespaces)) else {
        throw ValidationError("Unknown task '\(name)'.")
      }
      return task
    }
    let fixtures = try selectFixtures()
    let evalCases = try CaseGenerator.cases(
      tasks: selectedTasks,
      fixtures: fixtures,
      casesPerFixture: cases,
      seed: seed
    )

    if let showPrompt {
      guard let item = evalCases.first(where: { $0.id == showPrompt }) else {
        throw ValidationError(
          "No case '\(showPrompt)'. Cases: \(evalCases.map(\.id).joined(separator: ", "))"
        )
      }
      print(item.prompt)
      return
    }
    guard !model.isEmpty else { throw ValidationError("Give at least one --model.") }
    guard let url = URL(string: baseURL) else { throw ValidationError("Invalid --base-url.") }

    let client = ChatClient(
      baseURL: url,
      apiKey: apiKey ?? ProcessInfo.processInfo.environment["OPENAI_API_KEY"],
      timeout: timeout,
      maxTokens: maxTokens,
      jsonMode: jsonMode
    )

    var records: [Value] = []
    var summaries: [ModelSummary] = []
    for name in model {
      print("== \(name): \(evalCases.count) cases")
      var summary = ModelSummary(model: name)
      for item in evalCases {
        let answer: String
        var seconds = 0.0
        var failure: String?
        if name == "oracle" {
          answer = Oracle.answer(item.expected)
        } else {
          do {
            let reply = try await client.complete(
              model: name,
              system: systemPrompt,
              user: item.prompt
            )
            answer = reply.content
            seconds = reply.seconds
          } catch {
            answer = ""
            failure = (error as? ChatClient.Failure)?.description ?? error.localizedDescription
          }
        }
        let score =
          failure.map { CaseScore(score: 0, parsed: false, detail: "request failed: \($0)") }
          ?? Scorer.score(answer, expected: item.expected)
        summary.add(item, score: score, seconds: seconds)
        if verbose {
          let percent = String(format: "%5.1f%%", score.score * 100)
          print("  \(percent)  \(String(format: "%6.1fs", seconds))  \(item.id)  \(score.detail)")
        }
        records.append([
          "model": .string(name), "case": .string(item.id), "task": .string(item.task.rawValue),
          "fixture": .string(item.fixture), "score": .double(score.score),
          "parsed": .bool(score.parsed), "detail": .string(score.detail),
          "seconds": .double(seconds), "prompt": .string(item.prompt), "answer": .string(answer),
          "expected": .string(Oracle.answer(item.expected)),
        ])
      }
      summaries.append(summary)
    }

    print()
    printSummary(summaries, tasks: selectedTasks, fixtures: fixtures.map(\.name))

    if let output {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      let value: Value = [
        "seed": .int(Int(seed)), "base_url": .string(baseURL), "results": .array(records),
      ]
      try encoder.encode(value).write(to: URL(fileURLWithPath: output))
      print("\nWrote \(output)")
    }
  }

  private func selectFixtures() throws -> [Fixture] {
    var fixtures = builtinFixtures
    if let descriptors {
      let names = descriptors.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
      for name in names where !builtinFixtures.contains(where: { $0.name == name }) {
        throw ValidationError("Unknown descriptor '\(name)'. Use --list.")
      }
      fixtures = builtinFixtures.filter { names.contains($0.name) }
    } else if !descriptorFile.isEmpty {
      fixtures = []
    }
    for path in descriptorFile {
      let text = try String(contentsOfFile: path, encoding: .utf8)
      guard let bytes = HexFormat.parse(text), !bytes.isEmpty else {
        throw ValidationError("\(path) does not contain hex bytes.")
      }
      let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
      fixtures.append(Fixture(name: name, summary: path, bytes: bytes))
    }
    return fixtures
  }
}

struct ModelSummary {
  let model: String
  private(set) var scores: [EvalTask: [Double]] = [:]
  private(set) var byFixture: [String: [EvalTask: [Double]]] = [:]
  private(set) var seconds = 0.0
  private(set) var unparsed = 0

  init(model: String) { self.model = model }

  mutating func add(_ item: EvalCase, score: CaseScore, seconds: Double) {
    scores[item.task, default: []].append(score.score)
    byFixture[item.fixture, default: [:]][item.task, default: []].append(score.score)
    self.seconds += seconds
    if !score.parsed { unparsed += 1 }
  }

  func mean(_ task: EvalTask, fixture: String? = nil) -> Double? {
    let values = fixture.map { byFixture[$0]?[task] ?? [] } ?? scores[task] ?? []
    return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
  }
}

private func printSummary(_ summaries: [ModelSummary], tasks: [EvalTask], fixtures: [String]) {
  func cell(_ value: Double?) -> String {
    (value.map { String(format: "%.1f%%", $0 * 100) } ?? "-").leftPadded(10)
  }
  let width = max(24, (summaries.map(\.model.count).max() ?? 0) + 2)

  print(
    "Overall".padding(toLength: width, withPad: " ", startingAt: 0)
      + tasks.map { $0.rawValue.leftPadded(10) }.joined() + "unparsed".leftPadded(10)
      + "time".leftPadded(10)
  )
  for summary in summaries {
    print(
      summary.model.padding(toLength: width, withPad: " ", startingAt: 0)
        + tasks.map { cell(summary.mean($0)) }.joined() + "\(summary.unparsed)".leftPadded(10)
        + String(format: "%.0fs", summary.seconds).leftPadded(10)
    )
  }

  for summary in summaries {
    print("\nBy descriptor: \(summary.model)")
    for fixture in fixtures {
      print(
        "  " + fixture.padding(toLength: width - 2, withPad: " ", startingAt: 0)
          + tasks.map { cell(summary.mean($0, fixture: fixture)) }.joined()
      )
    }
  }
}

extension String {
  fileprivate func leftPadded(_ width: Int) -> String {
    count >= width ? " " + self : String(repeating: " ", count: width - count) + self
  }
}
