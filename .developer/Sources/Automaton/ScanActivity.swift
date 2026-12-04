import Foundation

struct ScanActivity: Codable, Equatable {
    enum Phase: String, Codable { case idle, reading, waiting, answered, notice }
    static let prefix = "@ezgame.activity "
    var requestID: UUID? = nil
    var phase: Phase
    var message: String = ""
    var question: String? = nil
    var choices: [String] = []
    var answers: [String] = []
}

enum WrittenPrompt {
    static let initial = "Answer for the target field in the language of the question. Follow the requested length. Return only the text to enter in the answer field."
}
