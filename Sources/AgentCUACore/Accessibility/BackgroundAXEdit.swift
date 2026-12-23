import CoreGraphics
import Foundation

/// Only `unavailable` permits the caller to try a different route. Once AXPress
/// has been sent a timeout is ambiguous, even if AX later reports an error.
public enum BackgroundClickResult: Equatable, Sendable {
    case pressed
    case virtualFocus
    case unavailable
}

enum BackgroundAXError: Error, Equatable, LocalizedError {
    case selectionNotUnique
    case wrongWindow
    case protectedField
    case fieldUnavailable
    case changedField
    case unconfirmedPress(Int32)
    case unconfirmedEdit

    var errorDescription: String? {
        switch self {
        case .selectionNotUnique:
            "Select a unique match in the field. Supply the adjacent prefix or suffix if the text occurs more than once."
        case .wrongWindow:
            "background_unavailable: the element does not belong to the selected window. Observe that window and select the element again."
        case .protectedField:
            "background_unavailable: secure fields cannot be edited through background accessibility."
        case .fieldUnavailable:
            "background_unavailable: the field is not editable or its selection cannot be read safely. Observe again or select a writable field."
        case .changedField:
            "background_unavailable: the field changed since the virtual selection was made. Select the field again."
        case .unconfirmedPress(let status):
            "AXPress was attempted (status \(status)). Its effect is unknown. Observe the target before any further action."
        case .unconfirmedEdit:
            "The accessibility edit was attempted but could not be verified. Read the field before any further action."
        }
    }
}

/// AX ranges use UTF-16 offsets. Keep the direction of the selection so a
/// sequence such as Shift+Left, Shift+Right behaves like it would in a field.
struct AXVirtualSelection: Equatable {
    let anchor: Int
    let caret: Int

    init(anchor: Int, caret: Int) {
        self.anchor = anchor
        self.caret = caret
    }

    init(value: String, range: CFRange?) throws {
        let range = range ?? CFRange(location: value.utf16.count, length: 0)
        guard range.location >= 0, range.length >= 0, range.location <= value.utf16.count,
              range.length <= value.utf16.count - range.location,
              String.Index(String.Index(utf16Offset: range.location, in: value), within: value) != nil,
              String.Index(String.Index(utf16Offset: range.location + range.length, in: value), within: value) != nil else {
            throw BackgroundAXError.fieldUnavailable
        }
        self.init(anchor: range.location, caret: range.location + range.length)
    }

    var range: CFRange { CFRange(location: min(anchor, caret), length: abs(caret - anchor)) }

    /// Match exact text and context, including overlapping occurrences.
    /// The search units are UTF-16 for AX. The initializer rejects offsets
    /// splitting composed characters, including emoji sequences.
    static func match(in value: String, text: String, prefix: String = "", suffix: String = "",
                      mode: TextSelectionMode = .text) throws -> Self {
        guard !text.isEmpty else { throw BackgroundAXError.selectionNotUnique }
        let pattern = (prefix + text + suffix) as NSString
        let source = value as NSString
        let first = source.range(of: pattern as String, options: .literal)
        guard first.location != NSNotFound else { throw BackgroundAXError.selectionNotUnique }
        let next = first.location + 1
        guard source.range(of: pattern as String, options: .literal,
                           range: NSRange(location: next, length: source.length - next)).location == NSNotFound else {
            throw BackgroundAXError.selectionNotUnique
        }
        let start = first.location + prefix.utf16.count
        let end = start + text.utf16.count
        let selected = try Self(value: value, range: CFRange(location: start, length: end - start))
        switch mode {
        case .text: return selected
        case .before: return Self(anchor: start, caret: start)
        case .after: return Self(anchor: end, caret: end)
        }
    }

    private func moving(in value: String, left: Bool, jump: Bool, extend: Bool) -> Self? {
        guard let current = String.Index(String.Index(utf16Offset: caret, in: value), within: value) else { return nil }
        let destination: Int
        if jump {
            destination = left ? 0 : value.utf16.count
        } else if anchor != caret && !extend {
            destination = left ? min(anchor, caret) : max(anchor, caret)
        } else if left {
            destination = current == value.startIndex ? 0 : value.index(before: current).utf16Offset(in: value)
        } else {
            destination = current == value.endIndex ? caret : value.index(after: current).utf16Offset(in: value)
        }
        return Self(anchor: extend ? anchor : destination, caret: destination)
    }

    func edit(_ value: String, inserting text: String, replace: Bool) throws -> AXVirtualEdit {
        let range = replace ? CFRange(location: 0, length: value.utf16.count) : self.range
        guard let result = TextInputExpectation.replacing(value: value, selection: range, with: text) else {
            throw BackgroundAXError.fieldUnavailable
        }
        let end = range.location + text.utf16.count
        return AXVirtualEdit(value: result, selection: AXVirtualSelection(anchor: end, caret: end),
                             replaced: range, replacement: text)
    }

    /// Collapse repeated deletion to one selected-range edit. No key events are
    /// posted to the process, whose key window may be an unrelated sibling.
    func edit(_ value: String, chord: KeyChord, repeatCount: Int) throws -> AXVirtualEdit? {
        guard (1...100).contains(repeatCount) else { return nil }
        let flags = chord.flags
        let shift = flags.contains(.maskShift)
        var next = self
        switch chord.keyCode {
        case 0 where flags == .maskCommand:
            next = .init(anchor: 0, caret: value.utf16.count)
        case 51, 117:
            guard flags.isEmpty else { return nil }
            let left = chord.keyCode == 51
            // Deleting a selection consumes the first keypress.
            let edge = left ? min(anchor, caret) : max(anchor, caret)
            next = .init(anchor: left ? max(anchor, caret) : min(anchor, caret), caret: edge)
            for _ in 0..<(repeatCount - (anchor == caret ? 0 : 1)) {
                guard let step = next.moving(in: value, left: left, jump: false, extend: true) else {
                    throw BackgroundAXError.fieldUnavailable
                }
                next = step
            }
            return try next.edit(value, inserting: "", replace: false)
        case 115, 119, 123, 124:
            guard flags.subtracting([.maskCommand, .maskShift]).isEmpty else { return nil }
            let left = chord.keyCode == 115 || chord.keyCode == 123
            let jump = flags.contains(.maskCommand) || chord.keyCode == 115 || chord.keyCode == 119
            for _ in 0..<repeatCount {
                guard let step = next.moving(in: value, left: left, jump: jump, extend: shift) else {
                    throw BackgroundAXError.fieldUnavailable
                }
                next = step
            }
        default:
            return nil
        }
        return AXVirtualEdit(value: value, selection: next, replaced: nil, replacement: "")
    }
}

struct AXVirtualEdit {
    let value: String
    let selection: AXVirtualSelection
    let replaced: CFRange?
    let replacement: String
}
