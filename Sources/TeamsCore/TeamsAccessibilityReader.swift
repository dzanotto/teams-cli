import AppKit
import ApplicationServices

public enum TeamsReadError: Error {
    case accessibilityDenied
    case notRunning
    case accessibilityFailure(Int32)
}

public enum MediaControl: String {
    case microphone = "microphone-button"
    case camera = "video-button"
    case call = "hangup-button"
    case hand = "raisehands-button"
}

public struct TeamsSnapshot {
    public let windows: [WindowSnapshot]
    public let complete: Bool
    public let focusUnchanged: Bool?
    var handles: [Int: CallWindowHandles] = [:]
}

struct CallWindowHandles {
    let application: NSRunningApplication
    let window: AXUIElement
    var microphones: [AXUIElement] = []
    var cameras: [AXUIElement] = []
    var hangups: [AXUIElement] = []
    var hands: [AXUIElement] = []
    var ownVideos: [AXUIElement] = []

    func buttons(for control: MediaControl) -> [AXUIElement] {
        switch control {
        case .microphone: return microphones
        case .camera: return cameras
        case .call: return hangups
        case .hand: return hands
        }
    }
}

/// Reads controls only: no activation, events, AX actions, attribute writes, or permission prompts.
public final class TeamsAccessibilityReader {
    enum DiscoveryMode {
        /// Only microphone/camera reads may exclude a recognized main window.
        case normal
        /// Traverse all windows without main-window recognition.
        case full
        /// Traverse all windows and recognize main shells beyond the normal recognition limits.
        case audit
    }

    private let maxNodes = 12_000
    private let maxDepth = 80
    private let maxSeconds: TimeInterval = 8
    private let mainWindowNodeLimit = 256
    private let mainWindowDepthLimit = 24
    private let environment: AccessibilityReaderEnvironment
    private let timings: CommandTimings?
    private let mode: DiscoveryMode

    public convenience init() { self.init(environment: .live) }

    init(environment: AccessibilityReaderEnvironment, timings: CommandTimings? = nil,
         mode: DiscoveryMode = .normal) {
        self.environment = environment
        self.timings = timings
        self.mode = mode
    }

    public func read(control: MediaControl = .microphone, timeout: TimeInterval = 8) throws -> TeamsSnapshot {
        try readWithEvidence(control: control, timeout: timeout).snapshot
    }

    func readWithEvidence(control: MediaControl = .microphone, timeout: TimeInterval = 8) throws -> DiscoveryResult {
        try timings.measure("discovery") {
            timings?.increment("visited_nodes", by: 0)
            timings?.increment("attribute_calls", by: 0)
            timings?.increment("batch_attribute_calls", by: 0)
            timings?.increment("scan_attempts", by: 0)
            timings?.increment("excluded_main_windows", by: 0)
            let result = try discover(control: control, timeout: timeout)
            timings?.detail("complete", String(result.snapshot.complete))
            return result
        }
    }

    private func discover(control: MediaControl, timeout: TimeInterval) throws -> DiscoveryResult {
        guard environment.isTrusted() else { throw TeamsReadError.accessibilityDenied }
        let apps = environment.runningApplications("com.microsoft.teams2")
        guard !apps.isEmpty else { throw TeamsReadError.notRunning }
        let focusBefore = timings.measure("reader_focus_check", environment.captureFocus)
        let deadline = environment.uptime() + min(maxSeconds, max(0, timeout))

        // Chromium enables its native accessibility tree when the browser app's role is read.
        // Teams' web content is hosted by this background helper, not its main application.
        // Helpers can share a bundle ID; query only the browser executable, not renderers/utilities.
        for helper in environment.runningApplications("com.microsoft.teams2.helper") {
            guard helper.executableName == "Microsoft Teams WebView" else { continue }
            environment.setMessagingTimeout(helper.element, 0.25)
            timings?.increment("attribute_calls")
            _ = environment.copyAttribute(helper.element, kAXRoleAttribute)
        }

        var result = try scan(apps, control: control, deadline: deadline)
        var scans = [result.evidence]
        // The web tree can appear asynchronously after the role query. Retry once without
        // changing focus or enabling screen-reader mode. The scan itself is bounded.
        if environment.uptime() + 0.25 < deadline && result.snapshot.complete && !result.snapshot.windows.contains(where: { window in
            window.controls.contains(where: { $0.identifier == control.rawValue })
        }) {
            timings.measure("discovery_retry_wait") { environment.sleep(0.25) }
            result = try scan(apps, control: control, deadline: deadline)
            scans.append(result.evidence)
        }
        let snapshot = TeamsSnapshot(windows: result.snapshot.windows, complete: result.snapshot.complete,
                                     focusUnchanged: focusBefore.matches(timings.measure("reader_focus_check", environment.captureFocus)),
                                     handles: result.snapshot.handles)
        return DiscoveryResult(snapshot: snapshot, scans: scans)
    }

    private func scan(_ apps: [AccessibilityReaderApplication], control: MediaControl, deadline: TimeInterval) throws
        -> (snapshot: TeamsSnapshot, evidence: DiscoveryScanEvidence) {
        timings?.increment("scan_attempts")
        let scanTimings = timings?.makeDiscoveryTimings()
        defer {
            if let scanTimings { timings?.recordDiscoveryScan(scanTimings.scan) }
        }
        var visited = Set<AXUIElement>()
        var scheduled = Set<AXUIElement>()
        var complete = true
        var snapshots: [WindowSnapshot] = []
        var handles: [Int: CallWindowHandles] = [:]
        var windowEvidence: [WindowDiscoveryEvidence] = []

        for (applicationIndex, app) in apps.enumerated() {
            let root = app.element
            environment.setMessagingTimeout(root, 0.25)
            timings?.increment("attribute_calls")
            let (rawWindows, error) = environment.copyAttribute(root, kAXWindowsAttribute)
            guard error == .success, let windows = rawWindows as? [AXUIElement] else {
                throw TeamsReadError.accessibilityFailure(error.rawValue)
            }
            for window in windows {
                scanTimings?.beginWindow(snapshots.count + 1)
                defer { scanTimings?.endWindow() }
                var mainWindowRecognition = TeamsMainWindowRecognition()
                // Teams calls use separate windows. Only the known main shell is excluded;
                // unfamiliar windows retain full discovery. Audit mode verifies this layout
                // assumption with a full scan and never enables the early exit.
                let canExcludeMainWindow = mode == .normal &&
                    (control == .microphone || control == .camera)
                var windowComplete = true
                var windowSubrole: String?
                var callSurface: CallWindowSurface?
                var hasChatButton = false
                var hasVideoOptions = false
                var excludedMainWindow = false
                var windowVisitedNodes = 0
                var controls: [ControlSnapshot] = []
                var windowHandles = CallWindowHandles(application: app.application, window: window)
                var queue: [(AXUIElement, Int, Int)] = []
                if scheduled.count < maxNodes && scheduled.insert(window).inserted {
                    queue.append((window, 0, 0))
                } else {
                    windowComplete = false
                }
                var cursor = 0
                while cursor < queue.count {
                    guard visited.count < maxNodes, environment.uptime() < deadline else {
                        windowComplete = false
                        break
                    }
                    let (node, depth, branch) = queue[cursor]
                    cursor += 1
                    guard visited.insert(node).inserted else { continue }
                    timings?.increment("visited_nodes")
                    windowVisitedNodes += 1
                    scanTimings?.visit(branch: branch, depth: depth)
                    environment.setMessagingTimeout(node, 0.25)
                    let nodeAttributes = depth == 0 ? [kAXRoleAttribute, kAXChildrenAttribute, kAXSubroleAttribute] :
                        [kAXRoleAttribute, kAXChildrenAttribute]
                    let fields = attributes(node, nodeAttributes,
                                            group: "node_attributes", scanTimings: scanTimings, branch: branch)
                    if fields.failed {
                        windowComplete = false
                    }
                    let role = fields.values[0] as? String ?? ""
                    if depth == 0 && role == "AXWindow" {
                        windowSubrole = fields.values[2] as? String
                    }
                    scanTimings?.recordRole(role, branch: branch)
                    if role.isEmpty {
                        windowComplete = false
                    }
                    // Bound classification work to the shell prefix. Missing markers, errors,
                    // and call evidence fall back to the same traversal without restarting it.
                    let probeMainWindow = mode == .audit || (canExcludeMainWindow && windowComplete &&
                        windowVisitedNodes <= mainWindowNodeLimit && depth <= mainWindowDepthLimit &&
                        !mainWindowRecognition.hasCallControls)
                    if probeMainWindow && role == "AXComboBox" {
                        let identity = attributes(node, ["AXDOMIdentifier", kAXIdentifierAttribute],
                                                  group: "main_window_identifiers", scanTimings: scanTimings, branch: branch)
                        mainWindowRecognition.observe(role: role, identifiers: identity.values.compactMap { $0 as? String },
                                                      complete: !identity.failed)
                    }
                    if windowSubrole == "AXSystemDialog" && role == "AXGroup" && callSurface == nil {
                        let identity = attributes(node, ["AXDOMIdentifier", kAXIdentifierAttribute],
                                                  group: "preview_identifiers", scanTimings: scanTimings, branch: branch)
                        if identity.failed {
                            windowComplete = false
                        } else if identity.values.contains(where: { $0 as? String == "call-monitor-title-id" }) {
                            callSurface = .preview(applicationIndex: applicationIndex)
                        }
                    }
                    if control == .hand && role == "AXImage" {
                        let text = attributes(node, [kAXDescriptionAttribute], group: "image_labels",
                                              scanTimings: scanTimings, branch: branch)
                        if text.failed {
                            windowComplete = false
                        }
                        let indicator = ControlSnapshot(role: role, identifier: "", label: text.values[0] as? String ?? "")
                        if OwnVideoHandIndicator.matches(indicator) {
                            controls.append(indicator)
                            windowHandles.ownVideos.append(node)
                        }
                    }
                    if role == "AXButton" || role == "AXPopUpButton" {
                        let identity = attributes(node, ["AXDOMIdentifier", kAXIdentifierAttribute],
                                                  group: "button_identifiers", scanTimings: scanTimings, branch: branch)
                        if identity.failed {
                            windowComplete = false
                        }
                        let identifiers = identity.values.compactMap { $0 as? String }
                        if callSurface == nil && (windowSubrole == "AXDialog" || windowSubrole == "AXStandardWindow") {
                            // Some full meeting toolbars omit the Leave options menu.
                            hasChatButton = hasChatButton || (role == "AXButton" && identifiers.contains("chat-button"))
                            hasVideoOptions = hasVideoOptions || (role == "AXPopUpButton" && identifiers.contains("video-button-configure"))
                            let hasLeaveOptions = role == "AXPopUpButton" && identifiers.contains("hangup-button-more-options")
                            if hasLeaveOptions || (hasChatButton && hasVideoOptions) {
                                callSurface = .meeting(applicationIndex: applicationIndex)
                            }
                        }
                        if mode == .audit || canExcludeMainWindow {
                            mainWindowRecognition.observe(role: role, identifiers: identifiers, complete: !identity.failed)
                        }
                        if let identifier = identifiers.first(where: {
                            HangupControl.matches(role: role, identifier: $0) ||
                                (role == "AXButton" &&
                                    (["microphone-button", "video-button", "resume-button"].contains($0) ||
                                        (control == .hand && $0 == MediaControl.hand.rawValue)))
                        }) {
                            let text = attributes(node, [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute],
                                                  group: "control_labels", scanTimings: scanTimings, branch: branch)
                            if text.failed {
                                windowComplete = false
                            }
                            scanTimings?.recordControl(identifier, branch: branch)
                            let label = text.values.compactMap { $0 as? String }.first(where: { !$0.isEmpty }) ?? ""
                            controls.append(ControlSnapshot(role: role, identifier: identifier, label: label))
                            if identifier == "microphone-button" { windowHandles.microphones.append(node) }
                            if identifier == "video-button" { windowHandles.cameras.append(node) }
                            if identifier == "hangup-button" { windowHandles.hangups.append(node) }
                            if identifier == MediaControl.hand.rawValue { windowHandles.hands.append(node) }
                        }
                    }
                    if canExcludeMainWindow && probeMainWindow && windowComplete &&
                        mainWindowRecognition.result == .mainShell {
                        guard environment.uptime() < deadline else {
                            windowComplete = false
                            break
                        }
                        // Discard only the unvisited queue belonging to this window. Its
                        // prefix still counts toward the scan budget; later windows are fresh.
                        for (pending, _, _) in queue[cursor...] { scheduled.remove(pending) }
                        timings?.increment("excluded_main_windows")
                        excludedMainWindow = true
                        break
                    }
                    let children = fields.values[1] as? [AXUIElement] ?? []
                    if depth >= maxDepth {
                        if !children.isEmpty {
                            windowComplete = false
                        }
                    } else {
                        for child in children where !scheduled.contains(child) {
                            guard scheduled.count < maxNodes else {
                                windowComplete = false
                                break
                            }
                            scheduled.insert(child)
                            let childBranch = scanTimings?.branchForChild(of: branch, depth: depth + 1,
                                                                          siblingCount: children.count) ?? 0
                            queue.append((child, depth + 1, childBranch))
                        }
                    }
                }
                complete = complete && windowComplete
                let recognition: TeamsMainWindowRecognition.Result? = mode == .audit || canExcludeMainWindow ?
                    (windowComplete ? mainWindowRecognition.result : .incomplete) : nil
                let evidence = WindowDiscoveryEvidence(window: snapshots.count + 1, complete: windowComplete,
                                                       mainWindowRecognition: recognition,
                                                       excludedMainWindow: excludedMainWindow)
                windowEvidence.append(evidence)
                scanTimings?.recordWindowEvidence(evidence)
                var snapshot = WindowSnapshot(index: snapshots.count + 1, controls: controls)
                snapshot.callSurface = callSurface
                snapshots.append(snapshot)
                handles[snapshots.count] = windowHandles
            }
        }
        scanTimings?.finish(complete: complete)
        return (TeamsSnapshot(windows: snapshots, complete: complete, focusUnchanged: nil, handles: handles),
                DiscoveryScanEvidence(complete: complete, windows: windowEvidence))
    }

    private func attributes(_ element: AXUIElement, _ names: [String], group: String,
                            scanTimings: AccessibilityDiscoveryTimings?, branch: Int) -> AttributeValues {
        timings?.increment("attribute_calls")
        timings?.increment("batch_attribute_calls")
        let (raw, error) = timings.measureAggregate(group, record: { duration in
            scanTimings?.recordRequest(group, durationMS: duration, branch: branch)
        }) { environment.copyAttributes(element, names) }
        guard error == .success, let array = raw as? [Any], array.count == names.count else {
            return AttributeValues(values: Array(repeating: nil, count: names.count), failed: true)
        }
        var failed = false
        let values: [Any?] = array.map { item in
            if CFGetTypeID(item as CFTypeRef) == AXValueGetTypeID() {
                let wrapped = item as! AXValue
                if AXValueGetType(wrapped) == .axError {
                    var code = AXError.success
                    AXValueGetValue(wrapped, .axError, &code)
                    // Absent optional attributes and leaf children are ordinary. Communication
                    // failures or inaccessible nodes make the overall result inconclusive.
                    if code != .attributeUnsupported && code != .noValue { failed = true }
                    return nil
                }
            }
            return item
        }
        return AttributeValues(values: values, failed: failed)
    }
}

private struct AttributeValues {
    let values: [Any?]
    let failed: Bool
}
