import XCTest
import AppKit
@testable import ContextScribe

final class HotkeyTests: XCTestCase {
    private let ctrl: NSEvent.ModifierFlags = .control
    private let cmd: NSEvent.ModifierFlags = .command
    private let ctrlCmd: NSEvent.ModifierFlags = [.control, .command]

    func testDefaultsAreFnAndControlCommand() {
        XCTAssertEqual(AppConfig.StateDefaults.hotkeys, [.fn, .controlCommand])
    }

    func testDisplayStrings() {
        XCTAssertEqual(Hotkey.fn.displayString, "Fn")
        XCTAssertEqual(Hotkey.controlCommand.displayString, "⌃⌘")
        XCTAssertEqual(Hotkey([.command, .function, .option]).displayString, "Fn ⌥⌘")
        XCTAssertEqual(Hotkey.controlCommand.spokenName, "Control + Command")
        XCTAssertEqual(Hotkey.listDescription([.fn, .controlCommand]), "Fn or ⌃⌘")
    }

    func testIgnoresNonModifierFlags() {
        XCTAssertEqual(Hotkey([.function, .capsLock, .numericPad]), .fn)
    }

    func testStoredListRoundTripAndFallback() {
        let stored = [Hotkey.controlCommand, .fn].map(\.rawValue)
        XCTAssertEqual(Hotkey.decodeList(stored, default: [.fn]), [.controlCommand, .fn])
        XCTAssertEqual(Hotkey.decodeList(nil, default: [.fn]), [.fn])
        XCTAssertEqual(Hotkey.decodeList("garbage", default: [.fn]), [.fn])
        XCTAssertEqual(Hotkey.decodeList([0, -3], default: [.fn]), [.fn])
        // Duplicates and empty entries are dropped.
        XCTAssertEqual(Hotkey.decodeList([Hotkey.fn.rawValue, 0, Hotkey.fn.rawValue], default: []), [.fn])
    }

    func testFnHoldPressesAndReleases() {
        var tracker = HotkeyTracker(hotkeys: [.fn, .controlCommand])
        XCTAssertEqual(tracker.handle(flags: .function), [.pressed(.fn)])
        XCTAssertEqual(tracker.handle(flags: [.function, .capsLock]), [])
        XCTAssertEqual(tracker.handle(flags: []), [.released])
    }

    func testTwoKeyChordPressesOnSecondKeyAndReleasesOnFirstLift() {
        var tracker = HotkeyTracker(hotkeys: [.fn, .controlCommand])
        XCTAssertEqual(tracker.handle(flags: ctrl), [])
        XCTAssertEqual(tracker.handle(flags: ctrlCmd), [.pressed(.controlCommand)])
        XCTAssertEqual(tracker.handle(flags: cmd), [.released])
        XCTAssertEqual(tracker.handle(flags: []), [])
        // A second tap of the same chord works the same way.
        XCTAssertEqual(tracker.handle(flags: cmd), [])
        XCTAssertEqual(tracker.handle(flags: ctrlCmd), [.pressed(.controlCommand)])
        XCTAssertEqual(tracker.handle(flags: []), [.released])
    }

    func testReleasingIntoAConfiguredSubsetDoesNotPressIt() {
        var tracker = HotkeyTracker(hotkeys: [Hotkey(.control), .controlCommand])
        XCTAssertEqual(tracker.handle(flags: ctrl), [.pressed(Hotkey(.control))])
        // Adding ⌘ ends the ⌃ chord as a non-dictation gesture and starts ⌃⌘.
        XCTAssertEqual(tracker.handle(flags: ctrlCmd), [.invalidated, .pressed(.controlCommand)])
        // Lifting ⌘ leaves ⌃ held, but that is a release, not a fresh ⌃ press.
        XCTAssertEqual(tracker.handle(flags: ctrl), [.released])
        XCTAssertEqual(tracker.handle(flags: []), [])
    }

    func testExtraModifierInvalidatesHeldChord() {
        var tracker = HotkeyTracker(hotkeys: [.controlCommand])
        _ = tracker.handle(flags: ctrl)
        XCTAssertEqual(tracker.handle(flags: ctrlCmd), [.pressed(.controlCommand)])
        XCTAssertEqual(tracker.handle(flags: [.control, .command, .shift]), [.invalidated])
        // Lifting ⇧ returns to ⌃⌘ by removal, which must not count as a new press.
        XCTAssertEqual(tracker.handle(flags: ctrlCmd), [])
        XCTAssertEqual(tracker.handle(flags: []), [])
    }

    func testSupersetOfUnconfiguredChordDoesNotPress() {
        var tracker = HotkeyTracker(hotkeys: [.fn])
        XCTAssertEqual(tracker.handle(flags: [.function, .shift]), [])
        XCTAssertEqual(tracker.handle(flags: .function), [])  // removal, not a press
    }

    func testInvalidateEndsChordWithoutRelease() {
        var tracker = HotkeyTracker(hotkeys: [.controlCommand])
        _ = tracker.handle(flags: ctrlCmd)
        tracker.invalidate()
        XCTAssertNil(tracker.active)
        XCTAssertEqual(tracker.handle(flags: cmd), [])
        XCTAssertEqual(tracker.handle(flags: []), [])
    }

    func testChangingHotkeysResetsState() {
        var tracker = HotkeyTracker(hotkeys: [.fn])
        _ = tracker.handle(flags: .function)
        tracker.hotkeys = [.controlCommand]
        XCTAssertNil(tracker.active)
        XCTAssertEqual(tracker.handle(flags: ctrlCmd), [.pressed(.controlCommand)])
    }
}
