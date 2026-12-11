import ApplicationServices
import XCTest
@testable import TeamsCore

final class CallPreviewTests: XCTestCase {
    func testReadSelectsMeetingInEitherOrderAndPreservesOriginalWindowIndices() throws {
        for previewFirst in [true, false] {
            let stub = AccessibilityReaderStub()
            let preview = previewWindow(stub)
            let meeting = meetingWindow(stub)
            stub.values[stub.root]?[kAXWindowsAttribute] = previewFirst ? [preview, meeting] : [meeting, preview]
            for control in [MediaControl.microphone, .camera, .hand, .call] {
                let snapshot = try stub.read(control: control)
                let result = MicrophoneClassifier.assess(snapshot.windows, complete: snapshot.complete)
                XCTAssertEqual(result.state, .muted)
                XCTAssertEqual(result.windows.map(\.window), [previewFirst ? 2 : 1])
                XCTAssertEqual(result.excludedWindows, [ExcludedWindow(window: previewFirst ? 1 : 2, reason: "call_preview")])
            }
        }
    }

    func testUnrecognizedRolesAndNearMatchIdentifiersLeaveBothCallsEligible() throws {
        for (role, identifier, subrole, hasLeaveOptions) in [
            ("AXButton", "call-monitor-title-id", "AXSystemDialog", true),
            ("AXGroup", "call-monitor-title-id-other", "AXSystemDialog", true),
            ("AXGroup", "call-monitor-title-id", "AXDialog", true),
            ("AXGroup", "call-monitor-title-id", "AXSystemDialog", false)
        ] {
            let stub = AccessibilityReaderStub()
            previewWindow(stub, role: role, identifier: identifier, subrole: subrole)
            meetingWindow(stub, hasLeaveOptions: hasLeaveOptions)
            let snapshot = try stub.read()
            let result = MicrophoneClassifier.assess(snapshot.windows, complete: snapshot.complete)
            XCTAssertEqual(result.reason, "multiple_call_windows")
            XCTAssertTrue(result.excludedWindows.isEmpty)
        }
    }

    func testStandardMeetingAlongsidePreviewRequiresMeetingToolbar() throws {
        for hasLeaveOptions in [true, false] {
            let stub = AccessibilityReaderStub()
            previewWindow(stub)
            let main = stub.window()
            stub.values[main]?[kAXSubroleAttribute] = "AXStandardWindow"
            meetingWindow(stub, subrole: "AXStandardWindow", hasLeaveOptions: hasLeaveOptions)

            let snapshot = try stub.read()
            let result = MicrophoneClassifier.assess(snapshot.windows, complete: snapshot.complete)
            if hasLeaveOptions {
                XCTAssertEqual(result.state, .muted)
                XCTAssertEqual(result.windows.map(\.window), [3])
                XCTAssertEqual(result.excludedWindows, [ExcludedWindow(window: 1, reason: "call_preview")])
            } else {
                XCTAssertEqual(result.reason, "multiple_call_windows")
                XCTAssertEqual(result.windows.map(\.window), [1, 3])
                XCTAssertTrue(result.excludedWindows.isEmpty)
            }
        }
    }

    func testMeetingWithoutLeaveOptionsIsRecognizedByChatAndVideoOptionsInEitherOrder() throws {
        for chatFirst in [true, false] {
            let stub = AccessibilityReaderStub()
            let preview = previewWindow(stub)
            let main = stub.window()
            let chat = stub.button("chat-button")
            let videoOptions = stub.node("AXPopUpButton", attributes: [kAXIdentifierAttribute: "video-button-configure"])
            let meeting = meetingWindow(stub, subrole: "AXStandardWindow", hasLeaveOptions: false,
                                        extraControls: chatFirst ? [chat, videoOptions] : [videoOptions, chat])
            stub.values[stub.root]?[kAXWindowsAttribute] = chatFirst ? [preview, main, meeting] : [meeting, main, preview]

            let snapshot = try stub.read()
            let result = MicrophoneClassifier.assess(snapshot.windows, complete: snapshot.complete)
            XCTAssertEqual(result.state, .muted)
            XCTAssertEqual(result.windows.map(\.window), [chatFirst ? 3 : 1])
            XCTAssertEqual(result.excludedWindows, [ExcludedWindow(window: chatFirst ? 1 : 3, reason: "call_preview")])
        }
    }

    func testPartialOrMismatchedMeetingToolbarLeavesBothCallsEligible() throws {
        let chat = ("AXButton", "chat-button")
        let videoOptions = ("AXPopUpButton", "video-button-configure")
        let incompleteToolbars = [
            [chat], [videoOptions],
            [chat, ("AXButton", "video-button-configure")],
            [("AXPopUpButton", "chat-button"), videoOptions],
            [chat, ("AXPopUpButton", "video-button-configure-other")]
        ]
        for markers in incompleteToolbars {
            let stub = AccessibilityReaderStub()
            previewWindow(stub)
            let controls = markers.map { role, identifier in
                stub.node(role, attributes: ["AXDOMIdentifier": identifier])
            }
            meetingWindow(stub, hasLeaveOptions: false, extraControls: controls)

            let snapshot = try stub.read()
            let result = MicrophoneClassifier.assess(snapshot.windows, complete: snapshot.complete)
            XCTAssertEqual(result.reason, "multiple_call_windows")
            XCTAssertTrue(result.excludedWindows.isEmpty)
        }
    }

    func testMoreCallsAndMultiplePreviewsCannotAuthorizeSelection() throws {
        let stub = AccessibilityReaderStub()
        previewWindow(stub)
        meetingWindow(stub)
        meetingWindow(stub)
        var windows = try stub.read().windows
        let twoMeetings = CallWindowSelection(windows)
        XCTAssertEqual(twoMeetings.active.map(\.index), [2, 3])
        XCTAssertEqual(twoMeetings.failureReason(complete: true), "multiple_call_windows")
        windows[2].callSurface = windows[0].callSurface
        XCTAssertEqual(CallWindowSelection(windows).active.count, 3)
    }

    func testMeetingAndPreviewInDifferentTeamsProcessesRemainAmbiguous() throws {
        let stub = AccessibilityReaderStub()
        let preview = previewWindow(stub)
        let meeting = meetingWindow(stub)
        let otherApp = stub.node("AXApplication", attributes: [kAXWindowsAttribute: [meeting]])
        stub.values[stub.root]?[kAXWindowsAttribute] = [preview]
        stub.applications.append(stub.application(otherApp))
        let snapshot = try stub.read()
        XCTAssertEqual(CallWindowSelection(snapshot.windows).failureReason(complete: snapshot.complete), "multiple_call_windows")
    }

    func testLonePreviewAndHeldMeetingCannotSupplyAnActiveTarget() throws {
        let stub = AccessibilityReaderStub()
        previewWindow(stub)
        let meeting = meetingWindow(stub)
        let nodes = try XCTUnwrap(stub.values[meeting]?[kAXChildrenAttribute] as? [AXUIElement])
        let resume = stub.button("resume-button")
        stub.values[meeting]?[kAXChildrenAttribute] = nodes + [resume]
        let windows = try stub.read().windows
        for selection in [CallWindowSelection([windows[0]]), CallWindowSelection(windows)] {
            XCTAssertTrue(selection.active.isEmpty)
            XCTAssertEqual(selection.failureReason(complete: true), "only_call_preview")
            XCTAssertEqual(selection.failureReason(complete: false), "inspection_incomplete")
        }
        XCTAssertEqual(CallWindowSelection(windows).excludedWindows.map(\.reason), ["call_preview", "on_hold"])
    }

    func testFailedPreviewMarkerInspectionPreventsSelection() throws {
        let stub = AccessibilityReaderStub()
        previewWindow(stub)
        meetingWindow(stub)
        stub.batchOverride = { node, names in
            if names.contains("AXDOMIdentifier"), stub.values[node]?[kAXIdentifierAttribute] as? String == "call-monitor-title-id" {
                return (nil, .cannotComplete)
            }
            return nil
        }
        let snapshot = try stub.read()
        XCTAssertEqual(CallWindowSelection(snapshot.windows).failureReason(complete: snapshot.complete), "inspection_incomplete")
    }

    @discardableResult
    private func previewWindow(_ stub: AccessibilityReaderStub, role: String = "AXGroup",
                               identifier: String = "call-monitor-title-id", subrole: String = "AXSystemDialog") -> AXUIElement {
        let marker = stub.node(role, attributes: [kAXIdentifierAttribute: identifier])
        let window = stub.window([marker, stub.button(), stub.button("hangup-button", label: "Leave")])
        stub.values[window]?[kAXSubroleAttribute] = subrole
        return window
    }

    @discardableResult
    private func meetingWindow(_ stub: AccessibilityReaderStub, subrole: String = "AXDialog",
                               hasLeaveOptions: Bool = true, extraControls: [AXUIElement] = []) -> AXUIElement {
        var children = [stub.button(label: "Unmute mic"), stub.button("hangup-button", label: "Leave")] + extraControls
        if hasLeaveOptions {
            children.append(stub.node("AXPopUpButton", attributes: ["AXDOMIdentifier": "hangup-button-more-options"]))
        }
        let window = stub.window(children)
        stub.values[window]?[kAXSubroleAttribute] = subrole
        return window
    }
}
