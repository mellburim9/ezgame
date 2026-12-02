import Foundation

/// Serialises requests and makes a failed question eligible for another circle.
/// Methods and sender completions run on the main queue.
final class ClaudeQuestionSession {
    struct Request {
        let prompt: String
        let key: String
        let answerCount: Int
    }

    struct Answer {
        let picked: [Int]
    }

    typealias Sender = (String, @escaping (Result<String, Error>) -> Void) -> Void
    var onAutomaticRequest: (() -> Void)?
    var onStart: ((Request) -> Void)?
    var onReply: ((String) -> Void)?
    var onComplete: ((Request, Result<Answer, Error>) -> Void)?

    private let sender: Sender
    private var lastAutomaticKey: String?
    private var inFlight: Request?
    private var queued: (request: Request, automatic: Bool)?

    init(sender: @escaping Sender) { self.sender = sender }

    func requestAutomatically(_ request: Request) {
        guard request.key != lastAutomaticKey else { return }
        lastAutomaticKey = request.key
        onAutomaticRequest?()
        if request.key == inFlight?.key {
            // Returning to the question already being answered supersedes a queued scan,
            // but must not cancel a command the user explicitly typed.
            if queued?.automatic == true { queued = nil }
            return
        }
        if request.key == queued?.request.key { return }
        submit(request, automatic: true)
    }

    func requestManually(_ request: Request) { submit(request, automatic: false) }

    /// Cancel only automatic work from a reading scope that is no longer active.
    func invalidateAutomaticRequests() {
        cancelQueuedAutomaticRequest()
        lastAutomaticKey = nil
    }

    /// A new user-defined reading area supersedes an older automatic request still waiting.
    /// Keep the in-flight/successful key so a repeated circle does not duplicate that request.
    func cancelQueuedAutomaticRequest() {
        guard let waiting = queued, waiting.automatic else { return }
        if lastAutomaticKey == waiting.request.key { lastAutomaticKey = nil }
        queued = nil
    }

    /// A reply discarded by the caller's freshness check must not suppress the next circle.
    func allowAutomaticRetry(forKey key: String) {
        if lastAutomaticKey == key { lastAutomaticKey = nil }
    }

    private func submit(_ request: Request, automatic: Bool) {
        if inFlight != nil {
            if let previous = queued, previous.request.key != request.key,
               lastAutomaticKey == previous.request.key {
                lastAutomaticKey = nil
            }
            queued = (request, automatic)
            return
        }
        inFlight = request
        onStart?(request)
        sender(request.prompt) { [weak self] reply in
            self?.finish(request, reply: reply)
        }
    }

    private func finish(_ request: Request, reply: Result<String, Error>) {
        inFlight = nil
        let result: Result<Answer, Error>
        switch reply {
        case .failure(let error): result = .failure(error)
        case .success(let text):
            onReply?(text)
            if let picked = ClaudeCode.pickedAnswers(in: text, answerCount: request.answerCount) {
                result = .success(Answer(picked: picked))
            } else {
                result = .failure(AppError("no valid ANSWER: line in the reply"))
            }
        }
        // An older failure must not clear the key of a newer queued question.
        if case .failure = result, lastAutomaticKey == request.key {
            lastAutomaticKey = nil
        }
        onComplete?(request, result)
        if inFlight == nil, let next = queued {
            queued = nil
            submit(next.request, automatic: next.automatic)
        }
    }
}
