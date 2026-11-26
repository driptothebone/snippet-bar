import AppKit
import SwiftUI
import TicToolsTheme
import XCTest

// Opt-in visible QA only: real app views, synthetic state, no installed app.
// Local NSApp mouse events deliberately avoid AXPress (which opens the hidden
// native accessibility picker instead of the visible CRT child panel).
@MainActor private enum VisibleDropdownQA {
    static var output: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["CRT_DROPDOWN_UI_DIR"]!) }
    static func settle(_ seconds: Double = 0.25) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    static func log(_ text: String) { print("VISIBLE_QA pid=\(getpid()) \(text)"); fflush(stdout) }
    static func anchors(_ view: NSView) -> [NSView] {
        (String(describing: type(of: view)) == "Anchor" ? [view] : []) + view.subviews.flatMap(anchors)
    }
    static func click(_ point: NSPoint, in window: NSWindow) {
        log("NSApp mouseDown+mouseUp window=\(window.windowNumber) point=\(point)")
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
        settle()
    }
    static func open(_ anchor: NSView, in window: NSWindow) {
        click(anchor.convert(NSPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), to: nil), in: window)
    }
    static func key(_ code: UInt16, in window: NSWindow) {
        NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: code == 53 ? "\u{1b}" : code == 36 ? "\r" : "\u{f701}",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!)
        settle(0.08)
    }
    static func window<V: View>(_ view: V, title: String, size: NSSize, retro: Bool) -> NSWindow {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        if !NSApp.isRunning { NSApp.finishLaunching() }
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.title = title + " — ISOLATED QA FIXTURE"
        w.appearance = NSAppearance(named: retro ? .darkAqua : .aqua)
        w.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        w.center(); NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil)
        settle(0.9)
        log("WINDOW number=\(w.windowNumber) active=\(NSApp.isActive) key=\(w.isKeyWindow) frame=\(w.frame)")
        return w
    }
    static func ax(_ root: Any, depth: Int = 0) -> [[String: String]] {
        guard depth < 35, let node = root as? NSObject else { return [] }
        func value(_ key: String) -> Any? {
            node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) : nil
        }
        var result = [["role": value("accessibilityRole") as? String ?? "",
                       "label": value("accessibilityLabel") as? String ?? value("accessibilityTitle") as? String ?? "",
                       "value": String(describing: value("accessibilityValue") ?? ""),
                       "frame": NSStringFromRect((value("accessibilityFrame") as? NSValue)?.rectValue ?? .zero)]]
        for child in value("accessibilityChildren") as? [Any] ?? [] { result += ax(child, depth: depth + 1) }
        return result
    }
    static func saveAX(_ window: NSWindow, name: String, label: String) throws {
        let nodes = ax(window)
        try JSONSerialization.data(withJSONObject: nodes, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent(name + "-ax.json"))
        log("AX label=\(label) nodes=\(nodes.count) matches=\(nodes.filter { $0["label"] == label })")
        // In-process NSAccessibility traversal omits SwiftUI virtual children.
        // An external AX client must establish this gate; do not infer failure
        // or success from this diagnostic tree (even for an active app host).
        log("EXTERNAL_AX_REQUIRED label=\(label) active=\(NSApp.isActive) key=\(window.isKeyWindow)")
    }
    static func screenshot(_ window: NSWindow, name: String) throws {
        // A separate .app QA host has no Screen Recording grant. The approved
        // external driver captures it; never request/bypass permission here.
        if ProcessInfo.processInfo.environment["CRT_DROPDOWN_EXTERNAL_CAPTURE"] == "1" {
            log("EXTERNAL_SCREENSHOT_REQUIRED name=\(name) window=\(window.windowNumber)"); return
        }
        // Screen composition, not cacheDisplay: includes detached popup borders.
        var rect = window.frame
        for child in window.childWindows ?? [] where child.isVisible { rect = rect.union(child.frame) }
        rect = rect.insetBy(dx: -4, dy: -4)
        let screenTop = NSScreen.screens.first!.frame.maxY
        let region = "\(Int(rect.minX)),\(Int(screenTop - rect.maxY)),\(Int(rect.width)),\(Int(rect.height))"
        let task = Process(); task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-R" + region, output.appendingPathComponent(name + ".png").path]
        try task.run(); task.waitUntilExit()
        XCTAssertEqual(task.terminationStatus, 0, "Candidate-only composited screenshot")
        log("SCREENSHOT \(name) region=\(region) children=\(window.childWindows?.count ?? 0)")
    }
    static func popup(_ window: NSWindow) throws -> NSWindow {
        XCTAssertEqual(window.childWindows?.count, 1, "Pointer opened visual CRT child panel")
        let panel = try XCTUnwrap(window.childWindows?.first)
        XCTAssertTrue(panel.isVisible && panel.alphaValue == 1)
        XCTAssertTrue(window.frame.contains(panel.frame), "All popup edges bounded by real app window")
        log("POPUP frame=\(panel.frame) owner=\(window.frame)")
        return panel
    }
}

@testable import SnippetBar

@MainActor final class VisibleDropdownAcceptanceTests: XCTestCase {
    func testRealEditorKindDropdown() throws {
        guard let dir = ProcessInfo.processInfo.environment["CRT_DROPDOWN_UI_DIR"] else { throw XCTSkip("Opt-in visible isolated UI QA") }
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: dir), withIntermediateDirectories: true)
        // Save callback records only a synthetic value, never persistence or actions.
        for disabled in [true, false] {
            let document = SnippetDocument(categories: [.init(name: "QA", snippets: disabled ? (0..<3).map {
                .init(kind: .switch, name: "Synthetic switch \($0)", body: "fixture-only")
            } : [])])
            let snippet = SnippetDocument.Snippet(name: "Synthetic selection", body: "fixture-only")
            for theme in [VisualTheme.retro, .standard] {
                let (defaults, suite) = ThrowawayDefaults.make("SnippetBar.VisibleQA")
                defer { ThrowawayDefaults.remove(suite) }
                defaults.set(theme.rawValue, forKey: VisualTheme.defaultsKey)
                var savedKind: SnippetDocument.Kind?
                let window = VisibleDropdownQA.window(SnippetEditorSheet(state: .edit(category: "QA", snippet: snippet), document: document) {
                    _, _, _, _, _, kind in savedKind = kind
                }.themeRoot(brand: SnippetTheme.brand, allowsSweep: false).defaultAppStorage(defaults),
                    title: "Snippet Bar \(theme.rawValue) \(disabled ? "disabled" : "enabled")",
                    size: NSSize(width: 540, height: 620), retro: theme.isRetro)
                defer { window.close() }
                let prefix = theme.rawValue + (disabled ? "-disabled" : "-enabled")
                try VisibleDropdownQA.saveAX(window, name: prefix, label: "Kind")
                try VisibleDropdownQA.screenshot(window, name: prefix + "-editor-closed")
                guard theme.isRetro else {
                    VisibleDropdownQA.settle(min(60, Double(ProcessInfo.processInfo.environment["CRT_DROPDOWN_STANDARD_HOLD"] ?? "0") ?? 0))
                    continue
                }
                let anchor = try XCTUnwrap(VisibleDropdownQA.anchors(window.contentView!).first)
                VisibleDropdownQA.open(anchor, in: window)
                let panel = try VisibleDropdownQA.popup(window)
                try VisibleDropdownQA.screenshot(window, name: prefix + "-pointer-open-full-borders")
                if disabled { VisibleDropdownQA.settle(min(30, Double(ProcessInfo.processInfo.environment["CRT_DROPDOWN_UI_HOLD"] ?? "0") ?? 0)) }
                VisibleDropdownQA.click(NSPoint(x: 35, y: panel.frame.height - 39), in: panel)
                if disabled {
                    XCTAssertEqual(window.childWindows?.count, 1, "Disabled Switch ignores pointer")
                    VisibleDropdownQA.key(125, in: window); VisibleDropdownQA.key(36, in: window)
                    XCTAssertTrue(window.childWindows?.isEmpty ?? true, "Down/Return skips disabled Switch")
                } else {
                    XCTAssertTrue(window.childWindows?.isEmpty ?? true, "Pointer selected enabled Switch")
                }
                // Save by genuine pointer to actual view's Save button using AX frame.
                // XCTest's nonactivated host may expose no SwiftUI AX children.
                // Fixed-size candidate geometry is grounded in its fresh screenshot;
                // do not use AXPress or claim this fallback proves active native AX.
                let savePoint: NSPoint
                if let node = VisibleDropdownQA.ax(window).first(where: { $0["role"] == "AXButton" && $0["label"] == "Save" }) {
                    let rect = NSRectFromString(node["frame"]!)
                    savePoint = window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY))
                } else {
                    XCTAssertEqual(window.contentView!.bounds.size, NSSize(width: 540, height: 620))
                    savePoint = NSPoint(x: window.contentView!.bounds.maxX - 49, y: 36)
                }
                VisibleDropdownQA.click(savePoint, in: window)
                XCTAssertEqual(savedKind, disabled ? .text : .switch, "Selection reaches isolated save callback")
                VisibleDropdownQA.log("SAVE synthetic kind=\(String(describing: savedKind)) disabled=\(disabled)")
                VisibleDropdownQA.open(anchor, in: window); VisibleDropdownQA.key(53, in: window)
                XCTAssertTrue(window.childWindows?.isEmpty ?? true, "Escape dismisses")
                VisibleDropdownQA.open(anchor, in: window)
                VisibleDropdownQA.click(NSPoint(x: 12, y: 12), in: window)
                XCTAssertTrue(window.childWindows?.isEmpty ?? true, "Outside pointer dismisses")
                try VisibleDropdownQA.screenshot(window, name: prefix + "-dismissed")
                window.close()
            }
        }
        VisibleDropdownQA.log("NORMAL_FIXTURE_EXIT SnippetBar no installed product launched")
    }
}
