import AppKit

enum FileIO {
    /// AppKit can run a modal loop inside a pending terminateLater request.
    /// The main dispatch queue may be occupied by that request until we reply.
    static func reply(_ body: @escaping @MainActor @Sendable () -> Void) {
        RunLoop.main.perform(inModes: [.common, .modalPanel]) {
            MainActor.assumeIsolated { body() }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}
