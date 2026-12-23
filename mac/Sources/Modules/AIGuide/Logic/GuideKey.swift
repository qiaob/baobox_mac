import Foundation

/// `press` 的一个按键，如 `cmd+t`、`return`。纯逻辑，进 BaoboxTests。
struct GuideKey: Equatable {
    /// 虚拟键码（按美式键盘的位置）。
    let code: UInt16
    /// 归一后的键名：`return`、`t`。
    let name: String
    var command = false
    var shift = false
    var option = false
    var control = false

    var hasModifier: Bool { command || option || control }

    /// 单独按下去会打出一个字的键。
    var isCharacter: Bool { !hasModifier && name.count == 1 }

    /// ⌘⌫、⌥⌘⌫（访达里是立即删除）管的是列表里选中的。带 ⇧、⌃ 的是别的：访达的 ⇧⌘⌫ 是清倒废纸篓。
    var actsOnSelection: Bool { command && !shift && !control && name == "delete" }

    var text: String {
        ([control ? "ctrl" : nil, option ? "opt" : nil, shift ? "shift" : nil, command ? "cmd" : nil].compactMap { $0 } + [name])
            .joined(separator: "+")
    }

    static let maxSequence = 20

    /// 空格隔开的一串：`down down return`。
    static func sequence(_ text: String) throws -> [GuideKey] {
        let keys = try text.split(whereSeparator: \.isWhitespace).map { try GuideKey(parsing: String($0)) }
        guard !keys.isEmpty else { throw GuideArgumentError(message: "keys is required, e.g. cmd+t or \"down down return\"") }
        guard keys.count <= maxSequence else { throw GuideArgumentError(message: "at most \(maxSequence) keys in one call") }
        return keys
    }

    init(code: UInt16, name: String) {
        self.code = code
        self.name = name
    }

    init(parsing text: String) throws {
        var parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        let last = parts.popLast() ?? ""
        let name = Self.aliases[last] ?? last
        guard let code = Self.codes[name] else {
            throw GuideArgumentError(message: "unknown key \"\(GuideText.oneLine(text, limit: 30))\". Use names like return, tab, escape, space, delete, up, down, left, right, pageup, pagedown, home, end, f5, letters and digits, with cmd+, shift+, opt+, ctrl+. To enter text use type")
        }
        self.code = code
        self.name = name
        for part in parts {
            switch part {
            case "cmd", "command", "meta", "super": command = true
            case "shift": shift = true
            case "opt", "option", "alt": option = true
            case "ctrl", "control": control = true
            default: throw GuideArgumentError(message: "unknown modifier \"\(GuideText.oneLine(part, limit: 20))\". Use cmd, shift, opt or ctrl")
            }
        }
    }

    private static let aliases = [
        "enter": "return", "esc": "escape", "backspace": "delete", "del": "forwarddelete", "arrowup": "up", "arrowdown": "down",
        "arrowleft": "left", "arrowright": "right", "pgup": "pageup", "pgdn": "pagedown", "spacebar": "space", "minus": "-", "equal": "=",
        "comma": ",", "period": ".", "slash": "/",
    ]

    private static let codes: [String: UInt16] = [
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07, "c": 0x08, "v": 0x09, "b": 0x0B,
        "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10, "t": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16,
        "5": 0x17, "=": 0x18, "9": 0x19, "7": 0x1A, "-": 0x1B, "8": 0x1C, "0": 0x1D, "]": 0x1E, "o": 0x1F, "u": 0x20, "[": 0x21,
        "i": 0x22, "p": 0x23, "return": 0x24, "l": 0x25, "j": 0x26, "'": 0x27, "k": 0x28, ";": 0x29, "\\": 0x2A, ",": 0x2B,
        "/": 0x2C, "n": 0x2D, "m": 0x2E, ".": 0x2F, "tab": 0x30, "space": 0x31, "`": 0x32, "delete": 0x33, "escape": 0x35,
        "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76, "f5": 0x60, "f6": 0x61, "f7": 0x62, "f8": 0x64, "f9": 0x65, "f10": 0x6D,
        "f11": 0x67, "f12": 0x6F, "home": 0x73, "pageup": 0x74, "forwarddelete": 0x75, "end": 0x77, "pagedown": 0x79,
        "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E,
    ]
}
