import Foundation

/// Access checks and the running helper share the application's lifetime.
@MainActor
final class AccessSession: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var checking = false
    @Published private(set) var message = ""
    private let runner: Runner
    private var checks: Task<Void, Never>?

    init(runner: Runner) { self.runner = runner }

    func signIn(_ key: String) {
        guard !key.isEmpty, !checking, !active else { return }
        checking = true
        message = "Checking access…"
        checks = Task {
            while !Task.isCancelled {
                do {
                    let allowed = try await Registry.verify(key)
                    try Task.checkCancellation()
                    guard allowed else {
                        logout()
                        message = "Access denied. Check your key with the project owner."
                        return
                    }
                    runner.token = key
                    checking = false
                    active = true
                    message = ""
                    try await Task.sleep(nanoseconds: 30_000_000_000)
                } catch {
                    guard !Task.isCancelled else { return }
                    logout()
                    message = "Unable to verify access. Check your connection and try again."
                    return
                }
            }
        }
    }

    func logout() {
        checks?.cancel()
        checks = nil
        runner.stop()
        runner.token = ""
        active = false
        checking = false
        message = ""
    }
}
