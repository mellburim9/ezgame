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
