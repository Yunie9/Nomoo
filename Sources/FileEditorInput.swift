import AppKit
import WebKit

// Both editors post changes synchronously from their transaction handlers.
// A round trip on the same bridge drains earlier changes without copying a
// model, reserializing Markdown or waking a dormant editor.
@MainActor
enum FileEditorInput {
    static let timeout: TimeInterval = 3

    @MainActor
    struct Channel {
        let view: WKWebView
        let name: String

        // Background eviction can wait for a late reply. Only foreground
        // operations have a deadline and need to retain their callers.
        func acknowledge(_ completion: @escaping (Bool) -> Void) {
            view.callAsyncJavaScript("""
                if (window.nomooComposing) return false
                await window.webkit.messageHandlers[bridge].postMessage({})
                return !window.nomooComposing
                """, arguments: ["bridge": name], in: nil, in: .page) { result in
                    completion((try? result.get() as? Bool) == true)
                }
        }
    }

    static func observeComposition(in configuration: WKWebViewConfiguration) {
        let script = WKUserScript(source: """
            addEventListener('compositionstart', () => { window.nomooComposing = true }, true)
            addEventListener('compositionend', () => { window.nomooComposing = false }, true)
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        configuration.userContentController.addUserScript(script)
    }

    static func drain(_ documents: [DocumentPane], completion: @escaping (Bool) -> Void) {
        // A draft can look clean while a write is in flight (e.g. an undo).
        // Wait for its new baseline, then ask WebKit for the last keystroke.
        // Observe the whole batch before yielding. A second pane can fail
        // while the first one is still flushing or showing a conflict sheet.
        let writing = documents.filter(\.isSaving)
        if !writing.isEmpty {
            var remaining = writing.count
            var succeeded = true
            for pane in writing {
                pane.afterSave { ok in
                    if !ok { succeeded = false }
                    remaining -= 1
                    guard remaining == 0 else { return }
                    if succeeded { drain(documents, completion: completion) }
                    else { completion(false) }
                }
            }
            return
        }
        synchronize(documents) { ok in
            if ok, documents.contains(where: \.isSaving) {
                drain(documents, completion: completion)
            } else {
                completion(ok)
            }
        }
    }

    // A save needs the bridge barrier itself, without waiting on its own completion.
    static func synchronize(_ documents: [DocumentPane], completion: @escaping (Bool) -> Void) {
        let targets = documents.compactMap { pane in
            pane.prepareInputChannel().map { (pane, $0) }
        }
        guard !targets.isEmpty else { completion(true); return }
        var channels = [ObjectIdentifier: Channel]()
        for (_, channel) in targets { channels[ObjectIdentifier(channel.view)] = channel }
        wait(Array(channels.values)) { ok in
            completion(ok && targets.allSatisfy { pane, channel in
                pane.inputChannel?.view === channel.view && pane.draftIsCurrent
            })
        }
    }

    private static func wait(_ channels: [Channel], completion: @escaping (Bool) -> Void) {
        // A timeout must also work while AppKit awaits a terminateLater reply.
        // Drop all references to the close request before invoking a callback
        // that can itself present a modal dialog.
        var pending: ((Bool) -> Void)? = completion
        var remaining = channels.count
        let timer = Timer(timeInterval: timeout, repeats: false) { _ in
            MainActor.assumeIsolated {
                let done = pending
                pending = nil
                done?(false)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
        for channel in channels {
            channel.acknowledge { ok in
                guard let done = pending else { return }
                remaining -= 1
                guard !ok || remaining == 0 else { return }
                pending = nil
                timer.invalidate()
                done(ok)
            }
        }
    }

    static func reportFailure(in window: NSWindow?) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NomooAlert()
        alert.messageText = localized("Could not confirm the latest edit")
        alert.informativeText = localized("The file is still open. Finish typing or wait for the editor to respond, then try again.")
        alert.addCancelButton("Keep Open")
        alert.beginSheetModal(for: window)
    }
}
