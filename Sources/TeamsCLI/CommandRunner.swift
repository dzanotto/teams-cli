import Foundation
import TeamsCore

private let usage = """
Usage: teams-cli mic status [--json] [--window N]
       teams-cli mic <mute|unmute> [--json]
       teams-cli mic toggle [--json] [--timings]
       teams-cli camera status [--json] [--window N]
       teams-cli camera <on|off> [--json]
       teams-cli camera toggle [--json] [--timings]
       teams-cli hand status [--json] [--window N]
       teams-cli hand <raise|lower|toggle> [--json]
       teams-cli call end [--json]
       teams-cli --version

Status output: mic = muted/unmuted; camera = on/off; hand = raised/lowered.
Call end reports ended after verified closure of the selected call window.
Inconclusive reads report unknown or ambiguous, with a reason.

Hand status reads your own hand and does not raise or lower it.
Mic, camera, and hand commands set a desired state and verify it, acting only when a change is needed.
Toggle requests the opposite of the first confirmed state for the chosen control.
Call end leaves your call; Teams may change focus when the call window closes.
Calls on hold are excluded, including when selected with --window.
A recognized compact preview is excluded when Teams also exposes its full meeting window.
A lone recognized preview reports only_call_preview.
Never explicitly activates Teams, sends keys, or shows permission dialogs.

  --json       Print machine-readable status and per-window results.
  --timings    Mic/camera toggle only: emit a JSON timing record on stderr.
  --window N   Status only: inspect a window using its 1-based index from --json.
  -h, --help   Show this help, also after a command group or full command.
  --version    Show the build version; use on its own without other arguments.

Exit codes: 0 help, version, known state, or verified action;
            2 unknown/ambiguous; 3 accessibility denied;
            4 Teams not running; 5 read failure; 6 action refused/unverified;
            64 invalid arguments.
"""

private enum MediaCommand: String { case mic, camera, call, hand }
private enum Operation: String { case status, mute, unmute, toggle, on, off, end, raise, lower }

private struct Options {
    let media: MediaCommand
    let operation: Operation
    var json = false
    var timings = false
    var window: Int?

    init(_ arguments: [String]) throws {
        guard arguments.count >= 2, let media = MediaCommand(rawValue: arguments[0]),
              let operation = Operation(rawValue: arguments[1]) else { throw UsageError.invalid }
        switch (media, operation) {
        case (.mic, .status), (.camera, .status), (.hand, .status), (.mic, .toggle), (.camera, .toggle),
             (.mic, .mute), (.mic, .unmute), (.camera, .on), (.camera, .off), (.call, .end),
             (.hand, .raise), (.hand, .lower), (.hand, .toggle): break
        default: throw UsageError.invalid
        }
        self.media = media
        self.operation = operation
        var index = 2
        while index < arguments.count {
            switch arguments[index] {
            case "--json":
                guard !json else { throw UsageError.invalid }
                json = true
            case "--timings":
                guard !timings, operation == .toggle, media == .mic || media == .camera else {
                    throw UsageError.invalid
                }
                timings = true
            case "--window":
                guard window == nil, index + 1 < arguments.count,
                      let number = Int(arguments[index + 1]), number > 0 else { throw UsageError.invalid }
                window = number
                index += 1
            default: throw UsageError.invalid
            }
            index += 1
        }
        guard operation == .status || window == nil else { throw UsageError.invalid }
    }
}

private enum UsageError: Error { case invalid }

private struct WindowOutput: Encodable {
    let window: Int
    let state: String
}

private struct Output: Encodable {
    let media: MediaCommand
    let state: String
    let reason: String?
    let windows: [WindowOutput]
    let focusUnchanged: Bool?
    var excludedWindows: [ExcludedWindow] = []
    var action: String?
    var changed: Bool?
    var actionAttempted: Bool?
    var success: Bool?

    enum CodingKeys: String, CodingKey {
        case microphone, camera, call, hand, reason, windows, action, changed, success
        case focusUnchanged = "focus_unchanged"
        case excludedWindows = "excluded_windows"
        case actionAttempted = "action_attempted"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        let stateKey: CodingKeys
        switch media {
        case .mic: stateKey = .microphone
        case .camera: stateKey = .camera
        case .call: stateKey = .call
        case .hand: stateKey = .hand
        }
        try container.encode(state, forKey: stateKey)
        try container.encodeIfPresent(reason, forKey: .reason)
        try container.encode(windows, forKey: .windows)
        try container.encodeIfPresent(focusUnchanged, forKey: .focusUnchanged)
        try container.encode(excludedWindows, forKey: .excludedWindows)
        if let action {
            try container.encode(action, forKey: .action)
            try container.encode(changed, forKey: .changed)
            try container.encodeIfPresent(actionAttempted, forKey: .actionAttempted)
            try container.encodeIfPresent(success, forKey: .success)
        }
    }
}

/// Runs one invocation without exiting the process or accessing global streams.
struct CommandRunner {
    let handlers: CommandHandlers
    let writeStdout: (String) -> Void
    let writeStderr: (String) -> Void

    var timingClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var writeTimings: ((String) throws -> Void)? = nil

    func run(_ arguments: [String], startedAt: TimeInterval? = nil) -> Int32 {
        let timingStart = arguments.contains("--timings") ? (startedAt ?? timingClock()) : nil
        if arguments == ["--version"] {
            writeStdout("teams-cli \(BuildVersion.value)\n")
            return 0
        }

        if let last = arguments.last, ["--help", "-h"].contains(last),
           arguments.count == 1 ||
            (arguments.count == 2 && MediaCommand(rawValue: arguments[0]) != nil) ||
            (arguments.count == 3 && (try? Options(Array(arguments.prefix(2)))) != nil) {
            writeStdout(usage + "\n")
            return 0
        }

        let options: Options
        do { options = try Options(arguments) }
        catch { stderr(usage); return 64 }

        let timings = options.timings ? CommandTimings(startedAt: timingStart, clock: timingClock) : nil
        let code = execute(options, timings: timings)
        // Commands have returned through every cleanup defer, and normal output is complete.
        // Diagnostics must not change the action result, including if the sink fails.
        try? timings?.emit(command: "\(options.media.rawValue) \(options.operation.rawValue)", exitCode: code,
                           write: writeTimings ?? writeStderr)
        return code
    }

    private func execute(_ options: Options, timings: CommandTimings?) -> Int32 {
        do {
            if options.operation != .status {
                let output: Output
                switch options.media {
                case .mic:
                    let result = try options.operation == .toggle ? handlers.toggleMicrophone(timings) :
                        handlers.setMicrophone(options.operation == .mute ? .muted : .unmuted)
                    output = Output(media: .mic, state: result.state.rawValue, reason: result.reason,
                                    windows: result.windows.map { WindowOutput(window: $0.window, state: $0.state.rawValue) },
                                    focusUnchanged: result.focusUnchanged, excludedWindows: result.excludedWindows,
                                    action: options.operation.rawValue, changed: result.changed,
                                    actionAttempted: result.actionAttempted, success: result.success)
                case .camera:
                    let result = try options.operation == .toggle ? handlers.toggleCamera(timings) :
                        handlers.setCamera(options.operation == .on ? .on : .off)
                    output = Output(media: .camera, state: result.state.rawValue, reason: result.reason,
                                    windows: result.windows.map { WindowOutput(window: $0.window, state: $0.state.rawValue) },
                                    focusUnchanged: result.focusUnchanged, excludedWindows: result.excludedWindows,
                                    action: options.operation.rawValue, changed: result.changed,
                                    actionAttempted: result.actionAttempted, success: result.success)
                case .call:
                    let result = try handlers.endCall()
                    output = Output(media: .call, state: result.state.rawValue, reason: result.reason,
                                    windows: result.windows.map { WindowOutput(window: $0.window, state: $0.state.rawValue) },
                                    focusUnchanged: result.focusUnchanged, excludedWindows: result.excludedWindows,
                                    action: options.operation.rawValue, changed: result.changed,
                                    actionAttempted: result.actionAttempted, success: result.success)
                case .hand:
                    let result = try options.operation == .toggle ? handlers.toggleHand() :
                        handlers.setHand(options.operation == .raise ? .raised : .lowered)
                    output = Output(media: .hand, state: result.state.rawValue, reason: result.reason,
                                    windows: result.windows.map { WindowOutput(window: $0.window, state: $0.state.rawValue) },
                                    focusUnchanged: result.focusUnchanged, excludedWindows: result.excludedWindows,
                                    action: options.operation.rawValue, changed: result.changed,
                                    actionAttempted: result.actionAttempted, success: result.success)
                }
                return emit(output, json: options.json, timings: timings) ?? (output.success == true ? 0 : 6)
            }
            let control: MediaControl
            switch options.media {
            case .mic: control = .microphone
            case .camera: control = .camera
            case .hand: control = .hand
            case .call: throw UsageError.invalid
            }
            let snapshot = try handlers.readStatus(control)
            let windows = options.window.map { selected in snapshot.windows.filter { $0.index == selected } } ?? snapshot.windows
            if options.window != nil && windows.isEmpty {
                return emit(Output(media: options.media, state: "unknown", reason: "window_not_found", windows: [],
                                   focusUnchanged: snapshot.focusUnchanged), json: options.json, timings: timings) ?? 2
            }
            let output: Output
            switch options.media {
            case .mic:
                let assessment = MicrophoneClassifier.assess(windows, complete: snapshot.complete)
                output = Output(media: .mic, state: assessment.state.rawValue, reason: assessment.reason,
                                windows: assessment.windows.map { WindowOutput(window: $0.window, state: $0.state.rawValue) },
                                focusUnchanged: snapshot.focusUnchanged, excludedWindows: assessment.excludedWindows)
            case .camera:
                let assessment = CameraClassifier.assess(windows, complete: snapshot.complete)
                output = Output(media: .camera, state: assessment.state.rawValue, reason: assessment.reason,
                                windows: assessment.windows.map { WindowOutput(window: $0.window, state: $0.state.rawValue) },
                                focusUnchanged: snapshot.focusUnchanged, excludedWindows: assessment.excludedWindows)
            case .call:
                throw UsageError.invalid
            case .hand:
                let assessment = HandClassifier.assess(windows, complete: snapshot.complete)
                output = Output(media: .hand, state: assessment.state.rawValue, reason: assessment.reason,
                                windows: assessment.windows.map { WindowOutput(window: $0.window, state: $0.state.rawValue) },
                                focusUnchanged: snapshot.focusUnchanged, excludedWindows: assessment.excludedWindows)
            }
            return emit(output, json: options.json, timings: timings) ??
                (["muted", "unmuted", "on", "off", "raised", "lowered"].contains(output.state) ? 0 : 2)
        } catch {
            if error is UsageError { stderr(usage); return 64 }
            let status: String
            let reason: String
            let code: Int32
            switch error {
            case TeamsReadError.accessibilityDenied:
                status = "permission_denied"
                reason = "accessibility_permission_required"
                code = 3
            case TeamsReadError.notRunning:
                status = "not_running"
                reason = "teams_not_running"
                code = 4
            case TeamsReadError.accessibilityFailure(let axCode):
                status = "unknown"
                reason = "accessibility_error_\(axCode)"
                code = 5
            case MediaCommandError.commandInProgress:
                status = "unknown"
                reason = "command_in_progress"
                code = 6
            case MediaCommandError.lockUnavailable:
                status = "unknown"
                reason = "command_lock_unavailable"
                code = 6
            case MediaCommandError.accessibilitySetupUnavailable:
                status = "unknown"
                reason = "accessibility_setup_unavailable"
                code = 6
            case MediaCommandError.accessibilityCleanupFailed:
                status = "unknown"
                reason = "accessibility_cleanup_failed"
                code = 6
            default:
                status = "unknown"
                reason = "read_failed"
                code = 5
            }
            var output = Output(media: options.media, state: status, reason: reason, windows: [], focusUnchanged: nil)
            if options.operation != .status {
                output.action = options.operation.rawValue
                output.actionAttempted = false
                output.changed = false
                output.success = false
            }
            if let failure = emit(output, json: options.json, timings: timings) { return failure }
            if !options.json && code == 3 {
                stderr("Enable Accessibility for the terminal or launcher running this command in System Settings > Privacy & Security > Accessibility, then retry. See README.md for setup.")
            }
            return code
        }
    }

    private func stderr(_ message: String) {
        writeStderr(message + "\n")
    }

    /// Returns an exit code only when output encoding failed.
    private func emit(_ output: Output, json: Bool, timings: CommandTimings?) -> Int32? {
        timings?.recordOutcome(state: output.state, reason: output.reason, success: output.success,
                               attempted: output.actionAttempted, changed: output.changed)
        return timings.measure("result_output") { emitResult(output, json: json) }
    }

    private func emitResult(_ output: Output, json: Bool) -> Int32? {
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            do {
                let data = try encoder.encode(output)
                writeStdout(String(decoding: data, as: UTF8.self) + "\n")
            } catch {
                stderr("Could not encode status: \(error)")
                return 5
            }
        } else {
            writeStdout(output.state + "\n")
            if let reason = output.reason { stderr("Reason: \(reason)") }
            if output.state == "ambiguous" {
                for window in output.windows { stderr("Window \(window.window): \(window.state)") }
                if output.media != .call {
                    stderr("Use --window N to read one window. Indices can change when Teams windows open or close.")
                }
            }
        }
        return nil
    }
}
