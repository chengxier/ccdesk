import CoreGraphics
import Foundation

public struct KeyChord: Sendable, Equatable {
    public let flags: CGEventFlags
    public let keyCode: CGKeyCode
    public let modifierKeys: [KeyModifier]
    public let normalized: String
}

public struct KeyModifier: Sendable, Equatable {
    public let keyCode: CGKeyCode
    public let flag: CGEventFlags
}

public enum ActionPolicyError: Error, Equatable, LocalizedError, Sendable {
    case invalidKey(String)
    case invalidModifier(String)
    case textTooLong
    case invalidWait
    case invalidClickCount
    case invalidRepeatCount
    case invalidHold
    case invalidScroll
    case invalidCoordinate
    case batchTooLarge

    public var errorDescription: String? {
        switch self {
        case .invalidKey(let key): "Unsupported key: \(key)"
        case .invalidModifier(let modifier): "Unsupported modifier: \(modifier)"
        case .textTooLong: "A single text action may contain at most 4,000 characters."
        case .invalidWait: "Wait duration must be between 0 and 300,000 milliseconds."
        case .invalidClickCount: "A mouse click count must be between 1 and 3."
        case .invalidRepeatCount: "A key repeat count must be between 1 and 100."
        case .invalidHold: "A held key duration must be between 1 and 300,000 milliseconds."
        case .invalidScroll: "Scroll deltas must be finite and no larger than 10,000 points."
        case .invalidCoordinate: "Action coordinates must be finite."
        case .batchTooLarge: "A batch may contain at most 25 actions."
        }
    }
}

public enum ActionPolicy {
    private static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
        ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "backspace": 51, "delete": 51, "escape": 53, "esc": 53, "capslock": 57,
        "forwarddelete": 117, "forward_delete": 117,
        "left": 123, "arrowleft": 123, "right": 124, "arrowright": 124,
        "down": 125, "arrowdown": 125, "up": 126, "arrowup": 126, "home": 115, "end": 119,
        "pageup": 116, "page_up": 116, "pagedown": 121, "page_down": 121,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111, "f13": 105, "f14": 107,
        "f15": 113, "f16": 106, "f17": 64, "f18": 79, "f19": 80, "f20": 90,
    ]
    private static let modifiers: [String: CGEventFlags] = [
        "cmd": .maskCommand, "command": .maskCommand, "super": .maskCommand, "meta": .maskCommand, "⌘": .maskCommand,
        "shift": .maskShift, "ctrl": .maskControl, "control": .maskControl,
        "alt": .maskAlternate, "option": .maskAlternate, "opt": .maskAlternate, "⌥": .maskAlternate,
        "fn": .maskSecondaryFn,
    ]
    private static let modifierKeyCodes: [String: CGKeyCode] = [
        "cmd": 55, "command": 55, "super": 55, "meta": 55, "⌘": 55,
        "shift": 56,
        "ctrl": 59, "control": 59,
        "alt": 58, "option": 58, "opt": 58, "⌥": 58,
        "fn": 63,
    ]

    public static func validate(_ action: ComputerAction) throws {
        switch action {
        case .click(_, _, let clickCount, let modifiers), .clickAtCursor(_, let clickCount, let modifiers):
            try validateClick(clickCount: clickCount, modifiers: modifiers)
        case .clickPoint(_, let x, let y, _, let clickCount, let modifiers):
            guard x.isFinite, y.isFinite else { throw ActionPolicyError.invalidCoordinate }
            try validateClick(clickCount: clickCount, modifiers: modifiers)
        case .move(_, let x, let y, let modifiers):
            guard x.isFinite, y.isFinite else { throw ActionPolicyError.invalidCoordinate }
            try validateModifiers(modifiers)
        case .mouseDown(_, let x, let y, _), .mouseUp(_, let x, let y, _):
            guard x.isFinite, y.isFinite else { throw ActionPolicyError.invalidCoordinate }
        case .mouseDownAtCursor, .mouseUpAtCursor:
            break
        case .selectText(_, let text, let prefix, let suffix, _):
            guard !text.isEmpty, [text, prefix, suffix].allSatisfy({ $0.count <= 4_000 }) else {
                throw ActionPolicyError.textTooLong
            }
        case .secondaryAction(_, let name):
            guard !name.isEmpty && name.count <= 128 else { throw AccessibilityReaderError.invalidElement }
        case .typeText(let text, _, _):
            guard text.count <= 4_000 else { throw ActionPolicyError.textTooLong }
        case .pressKey(let chord, let repeatCount):
            _ = try parse(chord)
            guard (1...100).contains(repeatCount) else { throw ActionPolicyError.invalidRepeatCount }
        case .holdKey(let chord, let milliseconds):
            _ = try parse(chord)
            guard (1...300_000).contains(milliseconds) else { throw ActionPolicyError.invalidHold }
        case .scroll(_, let x, let y, let dx, let dy, _, let modifiers):
            guard [x, y, dx, dy].allSatisfy(\.isFinite), abs(dx) <= 10_000, abs(dy) <= 10_000 else {
                throw ActionPolicyError.invalidScroll
            }
            try validateModifiers(modifiers)
        case .scrollAtCursor(_, let amount, let modifiers):
            guard amount.isFinite, amount > 0, amount <= 10_000 else { throw ActionPolicyError.invalidScroll }
            try validateModifiers(modifiers)
        case .drag(_, let fromX, let fromY, let toX, let toY, let modifiers):
            guard [fromX, fromY, toX, toY].allSatisfy(\.isFinite) else { throw ActionPolicyError.invalidCoordinate }
            try validateModifiers(modifiers)
        case .wait(let milliseconds):
            guard (0...300_000).contains(milliseconds) else { throw ActionPolicyError.invalidWait }
        }
    }

    public static func validateBatch(_ actions: [ComputerAction]) throws {
        guard actions.count <= 25 else { throw ActionPolicyError.batchTooLarge }
        for action in actions { try validate(action) }
    }

    private static func validateClick(clickCount: Int, modifiers: [String]) throws {
        guard (1...3).contains(clickCount) else { throw ActionPolicyError.invalidClickCount }
        try validateModifiers(modifiers)
    }

    private static func validateModifiers(_ modifiers: [String]) throws {
        if !modifiers.isEmpty { _ = try parse((modifiers + ["a"]).joined(separator: "+")) }
    }

    public static func parse(_ chord: String) throws -> KeyChord {
        let parts = chord.split(whereSeparator: { $0 == "+" }).map { String($0).trimmingCharacters(in: .whitespaces).lowercased() }
        if parts.count == 1, let modifier = parts.first,
           let flag = modifiers[modifier], let keyCode = modifierKeyCodes[modifier] {
            return KeyChord(flags: flag, keyCode: keyCode, modifierKeys: [], normalized: modifier)
        }
        guard let key = parts.last, !key.isEmpty, let keyCode = keyCodes[key] else {
            throw ActionPolicyError.invalidKey(chord)
        }
        var flags: CGEventFlags = []
        var modifierKeys: [KeyModifier] = []
        for modifier in parts.dropLast() {
            guard let value = modifiers[modifier] else { throw ActionPolicyError.invalidModifier(modifier) }
            flags.insert(value)
            if let keyCode = modifierKeyCodes[modifier], !modifierKeys.contains(where: { $0.flag == value }) {
                modifierKeys.append(KeyModifier(keyCode: keyCode, flag: value))
            }
        }
        return KeyChord(flags: flags, keyCode: keyCode, modifierKeys: modifierKeys,
                        normalized: parts.joined(separator: "+"))
    }
}
