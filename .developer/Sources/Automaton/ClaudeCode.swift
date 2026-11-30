import Foundation

/// Sends the question and answers held in memory (the last scan) to Claude Code, by running
/// `claude -p` in print mode, and hands back its reply.
enum ClaudeCode {
    static let defaultInstruction = "Which answer is correct?"

    /// The text sent to Claude: the instruction (by default, which answer is correct), the question and
    /// the lettered answers, and the request to end with an `ANSWER:` line the app can read.
    /// nil when there are no answers to send.
    static func prompt(elements: [QuizElement], instruction: String? = nil) -> String? {
        let answers = elements.filter { $0.id != .question }
        guard !answers.isEmpty else { return nil }
        let given = instruction?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var lines = [given.isEmpty ? defaultInstruction : given, ""]
        if let question = elements.first(where: { $0.id == .question }), !flat(question.text).isEmpty {
            lines += ["Question: " + flat(question.text), ""]
        }
        lines.append("Answers:")
        for answer in answers { lines.append("\(answer.id.short). \(flat(answer.text))") }
        lines += ["", "End your reply with one last line of the form `ANSWER: <letters>` naming the correct answer"
                      + " letter(s) from the list above, e.g. `ANSWER: B` or `ANSWER: A, C`."]
        return lines.joined(separator: "\n")
    }

    /// The answers Claude picked, read from the last `ANSWER:` line of its reply (0 = answer_a).
    /// Letters beyond `answerCount` are ignored. nil when there's no such line or no valid letter.
    static func pickedAnswers(in reply: String, answerCount: Int) -> [Int]? {
        let line = reply.split(whereSeparator: \.isNewline).reversed().first {
            $0.range(of: "ANSWER:", options: .caseInsensitive) != nil
        }
        guard let line, let marker = line.range(of: "ANSWER:", options: .caseInsensitive) else { return nil }
        let picked = line[marker.upperBound...]
            .split { !$0.isLetter }   // "A, C" / "**B**" / "A and C" → words
            .filter { $0.count == 1 }
            .compactMap { word -> Int? in
                guard let c = word.uppercased().unicodeScalars.first, c.value >= 65 else { return nil }
                let i = Int(c.value) - 65
                return i < answerCount ? i : nil
            }
        let unique = Array(Set(picked)).sorted()
        return unique.isEmpty ? nil : unique
    }

    /// Runs `claude -p` with `prompt` on a background queue; `completion` is called on the main queue
    /// with Claude's reply or an error.
    static func send(_ prompt: String, completion: @escaping (Result<String, Error>) -> Void) -> Process? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["claude", "-p", "--tools", "", "--", prompt]
        // `claude` is usually in ~/.local/bin, which may be missing from PATH.
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = (env["PATH"].map { $0 + ":" } ?? "") + "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin"
        env.removeValue(forKey: "AUTOMATON_SESSION")
        process.environment = env
        // Our own stdin is read for terminal commands; don't let claude take it.
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        do { try process.run() } catch {
            DispatchQueue.main.async { completion(.failure(error)) }
            return nil
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let output = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let result: Result<String, Error> = process.terminationStatus == 0
                ? .success(text) : .failure(AppError("Claude exited (\(process.terminationStatus)): \(text)"))
            DispatchQueue.main.async { completion(result) }
        }
        return process
    }

    private static func flat(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}
