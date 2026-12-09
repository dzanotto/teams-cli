import Foundation

/// Teams exposes the primary Leave control as either a button or a popup button.
/// Keep the exact identifier requirement so adjacent menu controls cannot match.
enum HangupControl {
    static func matches(role: String, identifier: String) -> Bool {
        identifier == "hangup-button" && (role == "AXButton" || role == "AXPopUpButton")
    }

    static func matches(_ control: ControlSnapshot) -> Bool {
        matches(role: control.role, identifier: control.identifier)
    }
}

/// The same call eligibility rules apply to media controls and leaving a call.
struct CallWindowSelection {
    let active: [WindowSnapshot]
    let excludedWindows: [ExcludedWindow]

    init(_ windows: [WindowSnapshot]) {
        let calls = windows.filter { window in
            window.controls.contains(where: HangupControl.matches)
        }
        func isHeld(_ window: WindowSnapshot) -> Bool {
            window.controls.contains { $0.role == "AXButton" && $0.identifier == "resume-button" }
        }
        let nonHeld = calls.filter { !isHeld($0) }
        let previews = nonHeld.filter { window in
            if case .preview = window.callSurface { return true }
            return false
        }
        // Exclude a duplicate only with positive evidence for the full meeting in the same process.
        // A lone preview can identify itself, but cannot supply a full meeting target.
        var excludedPreview: Int?
        if previews.count == 1, case let .preview(applicationIndex) = previews[0].callSurface,
           nonHeld.count == 1 || nonHeld.contains(where: { $0.callSurface == .meeting(applicationIndex: applicationIndex) }) {
            excludedPreview = previews[0].index
        }
        active = nonHeld.filter { $0.index != excludedPreview }
        excludedWindows = calls.compactMap { window in
            if window.index == excludedPreview { return ExcludedWindow(window: window.index, reason: "call_preview") }
            if isHeld(window) { return ExcludedWindow(window: window.index, reason: "on_hold") }
            return nil
        }
    }

    func failureReason(complete: Bool) -> String? {
        if !complete { return "inspection_incomplete" }
        if active.isEmpty {
            if excludedWindows.contains(where: { $0.reason == "call_preview" }) { return "only_call_preview" }
            return excludedWindows.isEmpty ? "no_call_controls" : "all_calls_on_hold"
        }
        if active.count > 1 { return "multiple_call_windows" }
        return nil
    }
}

enum ControlLabel {
    static func matches(_ label: String, action: String) -> Bool {
        let normalized = label.split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ").lowercased()
        if normalized == action { return true }
        let prefix = action + " ("
        guard normalized.hasPrefix(prefix), normalized.hasSuffix(")") else { return false }
        let shortcut = String(normalized.dropFirst(prefix.count).dropLast())
        // A shortcut suffix is permitted; arbitrary extra descriptive text is not.
        let pattern = #"^(?:(?:⌘|⇧|⌃|⌥|command|cmd|control|ctrl|shift|option|alt|comando|controllo|maiusc)[ +\-]*)+[a-z0-9]$"#
        return shortcut.range(of: pattern, options: .regularExpression) != nil
    }
}
