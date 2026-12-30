import AppKit

enum SyntaxHighlight {
    enum Kind: Equatable {
        case keyword, string, comment, number, path, directive
    }

    enum SyntaxPalette {
        private static func adaptive(dark: (CGFloat, CGFloat, CGFloat), light: (CGFloat, CGFloat, CGFloat)) -> NSColor {
            NSColor(name: nil) { appearance in
                let components = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
                return NSColor(srgbRed: components.0, green: components.1, blue: components.2, alpha: 1)
            }
        }

        private static let keyword = adaptive(dark: (0.76, 0.70, 1.0), light: (0.35, 0.24, 0.65))
        private static let string = adaptive(dark: (0.94, 0.76, 0.52), light: (0.54, 0.31, 0.06))
        private static let comment = adaptive(dark: (0.62, 0.69, 0.76), light: (0.32, 0.40, 0.48))
        private static let number = adaptive(dark: (0.55, 0.81, 0.90), light: (0.04, 0.40, 0.50))
        private static let path = adaptive(dark: (0.64, 0.78, 0.94), light: (0.13, 0.33, 0.58))
        private static let directive = adaptive(dark: (0.94, 0.76, 0.52), light: (0.54, 0.31, 0.06))

        static func color(for kind: SyntaxHighlight.Kind) -> NSColor {
            switch kind {
            case .keyword: return keyword
            case .string: return string
            case .comment: return comment
            case .number: return number
            case .path: return path
            case .directive: return directive
            }
        }
    }

    struct Token: Equatable {
        let range: NSRange
        let kind: Kind
    }

    enum Language: Equatable {
        case slash, hash, json, ignore, plain

        static func detect(_ url: URL?) -> Language {
            guard let url else { return .plain }
            let name = url.lastPathComponent.lowercased()
            if [".gitignore", ".dockerignore", ".ignore"].contains(name) { return .ignore }
            if ["dockerfile", "makefile", ".env"].contains(name) || name.hasPrefix(".env.") { return .hash }
            switch url.pathExtension.lowercased() {
            case "ts", "tsx", "js", "jsx", "mjs", "cjs", "swift", "java", "kt", "kts",
                 "go", "rs", "c", "cc", "cpp", "h", "hpp", "cs", "css", "scss":
                return .slash
            case "py", "sh", "bash", "zsh", "rb", "yaml", "yml", "toml":
                return .hash
            case "json", "jsonc": return .json
            default: return .plain
            }
        }
    }

    private static let keywords: Set<String> = [
        "as", "async", "await", "break", "case", "catch", "class", "const", "continue",
        "default", "defer", "do", "else", "enum", "export", "extends", "false", "final",
        "for", "from", "func", "function", "guard", "if", "implements", "import", "in",
        "interface", "let", "match", "new", "nil", "none", "null", "package", "private",
        "protected", "protocol", "public", "return", "self", "static", "struct", "super",
        "switch", "this", "throw", "throws", "trait", "true", "try", "type", "typealias",
        "undefined", "var", "while", "with", "yield", "and", "def", "elif", "except",
        "finally", "is", "lambda", "not", "or", "pass", "raise"
    ]

    static func tokens(in text: String, language: Language) -> [Token] {
        guard language != .plain, text.utf16.count <= 160_000 else { return [] }
        let characters = Array(text.utf16)
        let source = text as NSString
        let count = characters.count
        var index = 0
        var result: [Token] = []
        func add(_ start: Int, _ end: Int, _ kind: Kind) {
            if end > start { result.append(Token(range: NSRange(location: start, length: end - start), kind: kind)) }
        }
        func identifier(_ c: UInt16) -> Bool {
            (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c) || c == 95 || c == 36
        }
        while index < count {
            if result.count >= 15_000 { return [] }
            let start = index
            let c = characters[index]
            if language == .ignore {
                while index < count && characters[index] != 10 && characters[index] != 13 { index += 1 }
                if index > start {
                    add(start, index, c == 35 ? .comment : (c == 33 ? .directive : .path))
                }
                while index < count && (characters[index] == 10 || characters[index] == 13) { index += 1 }
            } else if (language == .hash && c == 35) ||
                      ((language == .slash || language == .json) && c == 47 && index + 1 < count && characters[index + 1] == 47) {
                while index < count && characters[index] != 10 && characters[index] != 13 { index += 1 }
                add(start, index, .comment)
            } else if (language == .slash || language == .json) && c == 47 && index + 1 < count && characters[index + 1] == 42 {
                index += 2
                while index + 1 < count && !(characters[index] == 42 && characters[index + 1] == 47) { index += 1 }
                index = index + 1 < count ? index + 2 : count
                add(start, index, .comment)
            } else if c == 34 || (language != .json && (c == 39 || c == 96)) {
                index += 1
                while index < count {
                    if characters[index] == 92 {
                        index = min(index + 2, count)
                    } else if characters[index] == c {
                        index += 1
                        break
                    } else {
                        index += 1
                    }
                }
                add(start, index, .string)
            } else if (48...57).contains(c) {
                index += 1
                while index < count && ((48...57).contains(characters[index]) || characters[index] == 46 || characters[index] == 95) { index += 1 }
                add(start, index, .number)
            } else if identifier(c) {
                index += 1
                while index < count && identifier(characters[index]) { index += 1 }
                if keywords.contains(source.substring(with: NSRange(location: start, length: index - start))) {
                    add(start, index, .keyword)
                }
            } else {
                index += 1
            }
        }
        return result
    }
}
