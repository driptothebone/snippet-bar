import AppKit
import Carbon
import Foundation
import Observation

/// How one assigned shortcut fared at registration.
enum MacroRegistration: Equatable, Sendable {
    /// Live: pressing it in any app runs the snippet's action.
    case active
    /// Not live right now (a shortcut is being recorded).
    case paused
    /// Another snippet earlier in the list has the same shortcut and gets it.
    case duplicate(of: Selection)
    /// macOS refused it, usually because another app already uses it.
    case failed(OSStatus)

    var isProblem: Bool {
        switch self {
        case .active, .paused: false
        case .duplicate, .failed: true
        }
    }

    /// The one-line status Settings shows next to the shortcut.
    func note(for shortcut: SnippetShortcut, label: String) -> String {
        switch self {
        case .active: L("Works in any app.")
        case .paused: L("Paused while a shortcut is being recorded.")
        case let .duplicate(other): L("%@ is also assigned to “%@” (%@), which gets it.", String(describing: label), String(describing: other.name), String(describing: other.category))
        case let .failed(status) where status == OSStatus(eventHotKeyExistsErr):
            L("%@ is already used by another app or macOS.", String(describing: label))
        case let .failed(status): L("%@ could not be turned on (error %@).", String(describing: label), String(describing: status))
        }
    }
}

/// Which shortcuts to register for a document. Pure, so it is unit-tested.
enum MacroPlan {
    /// The shortcuts to register, in sidebar order. A shortcut used twice (a
    /// hand-edited file; the app and CLI refuse duplicates) is registered once,
    /// for its first snippet. Unusable shortcuts are skipped.
    static func registrable(_ document: SnippetDocument) -> [(selection: Selection, shortcut: SnippetShortcut)] {
        var seen = Set<SnippetShortcut>()
        var out: [(Selection, SnippetShortcut)] = []
        for assignment in document.shortcutAssignments where assignment.shortcut.problem == nil {
            guard seen.insert(assignment.shortcut).inserted else { continue }
            out.append((Selection(category: assignment.category, name: assignment.snippet.name), assignment.shortcut))
        }
        return out
    }

    /// Snippets whose shortcut an earlier snippet already holds.
    static func duplicates(_ document: SnippetDocument) -> [Selection: Selection] {
        var first: [SnippetShortcut: Selection] = [:]
        var out: [Selection: Selection] = [:]
        for assignment in document.shortcutAssignments {
            let selection = Selection(category: assignment.category, name: assignment.snippet.name)
            if let owner = first[assignment.shortcut] { out[selection] = owner } else { first[assignment.shortcut] = selection }
        }
        return out
    }
}

/// Registers global hot keys. The production one is Carbon
/// `RegisterEventHotKey`: no Accessibility permission, works while the app is
/// in the background. Tests inject a fake.
@MainActor
protocol HotKeyRegistering: AnyObject {
    var onPress: ((UInt32) -> Void)? { get set }
    func register(_ shortcut: SnippetShortcut, id: UInt32) -> OSStatus
    func unregisterAll()
}

@MainActor
final class CarbonHotKeyRegistrar: HotKeyRegistering {
    /// "SNPB".
    static let signature = OSType(0x534E_5042)
    var onPress: ((UInt32) -> Void)?
    /// The Carbon references, in a box the (nonisolated) deinit may release.
    private final class Registrations: @unchecked Sendable {
        var refs: [EventHotKeyRef] = []
        var handler: EventHandlerRef?

        func release() {
            for ref in refs { UnregisterEventHotKey(ref) }
            refs = []
            if let handler { RemoveEventHandler(handler) }
            handler = nil
        }
    }
    private let carbon = Registrations()

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let read = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                         nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard read == noErr, hotKeyID.signature == CarbonHotKeyRegistrar.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let address = UInt(bitPattern: context)
            let id = hotKeyID.id
            // Leave the Carbon callback before running the action (it may show an alert).
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let pointer = UnsafeRawPointer(bitPattern: address) else { return }
                    Unmanaged<CarbonHotKeyRegistrar>.fromOpaque(pointer).takeUnretainedValue().onPress?(id)
                }
            }
            return noErr
        }, 1, &spec, context, &carbon.handler)
    }

    func register(_ shortcut: SnippetShortcut, id: UInt32) -> OSStatus {
        var ref: EventHotKeyRef?
        // Exclusive: if another app already holds this combination exclusively,
        // macOS reports it instead of silently sharing it.
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers.carbonMask,
                                         EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
        if status == noErr, let ref { carbon.refs.append(ref) }
        return status
    }

    func unregisterAll() {
        for ref in carbon.refs { UnregisterEventHotKey(ref) }
        carbon.refs = []
    }

    /// Carbon holds an unretained pointer to this object: unregister and
    /// remove the handler before it goes.
    deinit { carbon.release() }
}

/// Keeps the registered hot keys in step with the snippets and reports each
/// assigned shortcut's state to Settings.
@MainActor
@Observable
final class MacroController {
    private(set) var registrations: [Selection: MacroRegistration] = [:]
    private(set) var isPaused = false
    @ObservationIgnored private let registrar: any HotKeyRegistering
    @ObservationIgnored private var idTable: [UInt32: Selection] = [:]
    /// Never reused, so a press queued before a re-registration cannot run
    /// the snippet that later got the same number.
    @ObservationIgnored private var nextID: UInt32 = 1
    @ObservationIgnored private var document = SnippetDocument(categories: [])
    @ObservationIgnored var onTrigger: ((Selection) -> Void)?

    init(registrar: any HotKeyRegistering) {
        self.registrar = registrar
        registrar.onPress = { [weak self] id in
            guard let self, !self.isPaused, let selection = self.idTable[id] else { return }
            self.onTrigger?(selection)
        }
    }

    /// Re-registers exactly the shortcuts `document` assigns.
    func apply(_ document: SnippetDocument) {
        self.document = document
        registrar.unregisterAll()
        idTable = [:]
        var outcome: [Selection: MacroRegistration] = [:]
        for (selection, owner) in MacroPlan.duplicates(document) { outcome[selection] = .duplicate(of: owner) }
        for entry in MacroPlan.registrable(document) {
            if isPaused { outcome[entry.selection] = .paused; continue }
            let id = nextID
            nextID = nextID == UInt32.max ? 1 : nextID + 1
            let status = registrar.register(entry.shortcut, id: id)
            if status == noErr {
                idTable[id] = entry.selection
                outcome[entry.selection] = .active
            } else {
                outcome[entry.selection] = .failed(status)
            }
        }
        registrations = outcome
    }

    /// While a shortcut is being recorded nothing fires, so pressing one that
    /// is already assigned records it instead of running it.
    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        apply(document)
    }
}

/// macOS's own shortcuts (System Settings › Keyboard › Keyboard Shortcuts):
/// Spotlight, Mission Control, screenshots and so on. A macro on one of them
/// may never fire, so the editor warns.
enum SystemShortcuts {
    static func isTakenByMacOS(_ shortcut: SnippetShortcut) -> Bool {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr, let array = unmanaged?.takeRetainedValue() as? [[String: Any]] else {
            return false
        }
        return array.contains { entry in
            guard (entry[kHISymbolicHotKeyEnabled as String] as? Bool) == true,
                  let code = entry[kHISymbolicHotKeyCode as String] as? Int,
                  let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int else { return false }
            let mask = modifiers & (cmdKey | optionKey | controlKey | shiftKey)
            return code == Int(shortcut.keyCode) && UInt32(mask) == shortcut.modifiers.carbonMask
        }
    }
}

/// The label the app shows for a shortcut: ⌃⌥⇧⌘ plus the character the
/// active keyboard layout prints on that key (so AZERTY shows A where US
/// shows Q), falling back to the US label.
enum SnippetShortcutLabel {
    static func text(_ shortcut: SnippetShortcut) -> String {
        guard shortcut.key.count == 1, let character = character(for: shortcut.keyCode) else { return shortcut.symbolPrefix + L(SnippetShortcut.label(for: shortcut.key)) }
        return shortcut.symbolPrefix + character.uppercased()
    }

    private static func character(for keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let layoutData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(layoutData).takeUnretainedValue() as Data
        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let pointer = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(pointer, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: chars, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

extension SnippetShortcut {
    /// The modifiers of a key event.
    static func modifiers(from flags: NSEvent.ModifierFlags) -> Modifiers {
        var modifiers: Modifiers = []
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        return modifiers
    }
}
