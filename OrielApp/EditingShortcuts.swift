import AppKit

@MainActor
enum EditingShortcuts {
    static func selector(for event: NSEvent) -> Selector? {
        let mod = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (mod, event.charactersIgnoringModifiers?.lowercased()) {
        case (.command, "a"): return #selector(NSText.selectAll(_:))
        case (.command, "c"): return #selector(NSText.copy(_:))
        case (.command, "x"): return #selector(NSText.cut(_:))
        case (.command, "v"): return #selector(NSText.paste(_:))
        case (.command, "z"): return Selector(("undo:"))
        case ([.command, .shift], "z"): return Selector(("redo:"))
        default: return nil
        }
    }

    static func action(for event: NSEvent, responder: NSResponder?) -> Selector? {
        guard responder is NSText, !(responder is NotesTextView) else { return nil }
        return selector(for: event)
    }
}
