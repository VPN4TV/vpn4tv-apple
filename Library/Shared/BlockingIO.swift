import Foundation

public enum BlockingIO {
    private static let queue = DispatchQueue(
        label: "io.nekohasekai.sing-box.blocking-io",
        qos: .userInitiated,
        attributes: .concurrent
    )

    public static func run<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                #if DEBUG
                    precondition(!Thread.isMainThread, "BlockingIO operation must not run on the main thread")
                #endif
                do {
                    try continuation.resume(returning: operation())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// VPN4TV: runs `operation` and waits for it no longer than `seconds`; it
    /// runs on after that. Whether it ended in time.
    @discardableResult
    public static func run(atMost seconds: TimeInterval, _ operation: @escaping @Sendable () -> Void) async -> Bool {
        let first = FirstOnly()
        return await withCheckedContinuation { continuation in
            queue.async {
                operation()
                if first.claim() { continuation.resume(returning: true) }
            }
            queue.asyncAfter(deadline: .now() + seconds) {
                if first.claim() { continuation.resume(returning: false) }
            }
        }
    }

    private final class FirstOnly: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = false

        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            defer { taken = true }
            return !taken
        }
    }

    public static func run<T: Sendable>(_ operation: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {
                #if DEBUG
                    precondition(!Thread.isMainThread, "BlockingIO operation must not run on the main thread")
                #endif
                continuation.resume(returning: operation())
            }
        }
    }
}
