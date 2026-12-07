import AppKit
import CoreGraphics
import Foundation

/// DSH companion helpers for the external overlay.
/// - Session navigation: focus DSH only (Cmd+K/OCR click was unreliable).
/// - Approval UI A (Chinese): answer via DSH's Enter/Esc shortcuts.
///   Detection is done in bridge.py (zstd log + SSE), no OCR here.
class DshSessionJumper {
    static let focusDelayMs: UInt32 = 300

    /// Ask the dsh-session-jump plugin to navigate to `sessionId`, then focus DSH.
    static func jump(to sessionId: String, title: String) {
        _ = title
        guard !sessionId.isEmpty else { return }
        let dir = NSString(string: "~/.dsh/session-jump").expandingTildeInPath
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let obj: [String: Any] = ["sessionId": sessionId,
                                  "at": Date().timeIntervalSince1970 * 1000]
        if let d = try? JSONSerialization.data(withJSONObject: obj) {
            try? d.write(to: URL(fileURLWithPath: dir + "/jump-request.json"), options: .atomic)
        }
        if let u = URL(string: "dsh://open") { NSWorkspace.shared.open(u) }
    }

    /// Activate DSH and press Enter (allow once) or Escape (reject) for UI A.
    static func answerApproval(allow: Bool) {
        // The overlay button click made the overlay the key window; give up
        // key status so CGEvent keys land in DSH's approval panel.
        NSApp.deactivate()
        if let w = NSApp.keyWindow { w.resignKey() }
        activateDsh()
        usleep(1_000_000) // 1s: wait for DSH to become frontmost + panel focus
        postKey(keyCode: allow ? 36 : 53, flags: []) // kVK_Return / kVK_Escape
        // fallback: a second press after a short delay in case the first
        // landed before the panel took focus.
        usleep(400_000)
        postKey(keyCode: allow ? 36 : 53, flags: [])
    }

    /// DSH 是否在运行（按 bundle id）。用于悬浮窗「DSH 存活即显示」。
    static func isDshRunning() -> Bool {
        return !NSRunningApplication.runningApplications(withBundleIdentifier: "com.deepseek.dsh").isEmpty
    }

    static func activateDsh() {
        if let u = URL(string: "dsh://open") { NSWorkspace.shared.open(u) }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.deepseek.dsh")
        for app in apps {
            app.activate(options: [.activateIgnoringOtherApps])
        }
    }

    static func dshWindow() -> CGRect? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list {
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            guard owner.contains("DeepSeek") || owner.contains("Harness") else { continue }
            guard let b = w[kCGWindowBounds as String] as? [String: Any],
                  let x = b["X"] as? Double, let y = b["Y"] as? Double,
                  let width = b["Width"] as? Double, let height = b["Height"] as? Double else { continue }
            return CGRect(x: x, y: y, width: width, height: height)
        }
        return nil
    }

    static func postKey(keyCode: UInt16, flags: CGEventFlags) {
        if let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true) {
            down.flags = flags
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) {
            up.flags = flags
            up.post(tap: .cghidEventTap)
        }
    }
}
