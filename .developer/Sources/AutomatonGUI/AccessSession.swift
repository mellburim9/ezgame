import Foundation

/// Access checks and the running helper share the application's lifetime.
@MainActor
final class AccessSession: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var checking = false
    @Published private(set) var message = ""
    @Published private(set) var canRetry = false
    private var retryKey: String?
    private let savedKey = SavedAccessKey()
    private let runner: Runner
    private var checks: Task<Void, Never>?

    init(runner: Runner) { self.runner = runner }

    func restore() {
        do {
            if let key = try savedKey.read() { verify(key, remember: false) }
        } catch {
            canRetry = true
            message = "Could not read the saved key. If macOS asks, allow EZGame to access its Keychain item. You can also unlock your login keychain and try again."
        }
    }

    func retry() {
        if let retryKey { verify(retryKey, remember: false) } else { restore() }
    }

    func signIn(_ key: String) { verify(key, remember: true) }

    private func verify(_ key: String, remember: Bool) {
        guard !key.isEmpty, !checking, !active else { return }
        canRetry = false
        retryKey = nil
        checking = true
        message = "Checking access…"
        checks = Task {
            var shouldSave = remember
            while !Task.isCancelled {
                do {
                    let allowed = try await Registry.verify(key)
                    try Task.checkCancellation()
                    guard allowed else {
                        endSession()
                        message = "Access denied. Check your key with the project owner."
                        forgetKey()
                        return
                    }
                    if checking { message = "" }
                    if shouldSave {
                        do { try savedKey.save(key) }
                        catch { message = "Signed in for this session. Keychain could not save your key." }
                        shouldSave = false
                    }
                    runner.token = key
                    checking = false
                    active = true
                    try await Task.sleep(nanoseconds: 30_000_000_000)
                } catch {
                    guard !Task.isCancelled else { return }
                    endSession()
                    if !remember || !shouldSave { retryKey = key; canRetry = true }
                    message = "Unable to verify access. Check your connection and try again."
                    return
                }
            }
        }
    }

    func logout() {
        endSession()
        forgetKey()
    }

    private func forgetKey() {
        do { try savedKey.remove() }
        catch { message += " Unable to remove the saved key from Keychain." }
    }

    private func endSession() {
        retryKey = nil
        canRetry = false
        checks?.cancel()
        checks = nil
        runner.stop()
        runner.token = ""
        active = false
        checking = false
        message = ""
    }
}
