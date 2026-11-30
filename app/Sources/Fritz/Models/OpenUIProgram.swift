import Foundation

/// The value and component expressions used by Fritz's OpenUI Lang library.
struct OpenUIProgram {
    indirect enum Expression {
        case text(String)
        case number(Double)
        case null
        case list([Expression])
        case reference(String)
        case call(String, [Expression])
    }

    private var definitions: [String: Expression] = [:]
    private var definitionOrder: [String] = []

    init(_ source: Substring, streaming: Bool) {
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let completeLines = streaming ? lines.dropLast() : lines[...]
        for line in completeLines {
            var parser = Statement(line)
            guard let (name, value) = parser.parse() else { continue }
            if definitions[name] == nil { definitionOrder.append(name) }
            definitions[name] = value
        }
    }

    func root() -> Expression? {
        guard let entry = definitions["root"] ?? fallbackRoot else { return nil }
        var budget = 2_048
        return expand(entry, path: [], depth: 0, budget: &budget)
    }

    private var fallbackRoot: Expression? {
        for name in definitionOrder {
            if case .call("Stack", _) = definitions[name] { return definitions[name] }
        }
        return nil
    }

    // Cap both nesting and total expansion. A small program can refer to the
    // same subtree many times, or contain cycles in otherwise valid layouts.
    private func expand(_ value: Expression, path: Set<String>, depth: Int, budget: inout Int) -> Expression {
        guard depth < 24, budget > 0 else { return .null }
        budget -= 1
        switch value {
        case .reference(let name):
            guard let target = definitions[name], !path.contains(name) else { return .null }
            return expand(target, path: path.union([name]), depth: depth + 1, budget: &budget)
        case .list(let values):
            return .list(expand(values, path: path, depth: depth + 1, budget: &budget))
        case .call(let name, let args):
            return .call(name, expand(args, path: path, depth: depth + 1, budget: &budget))
        default:
            return value
        }
    }

    private func expand(_ values: [Expression], path: Set<String>, depth: Int, budget: inout Int) -> [Expression] {
        var expanded: [Expression] = []
        for value in values {
            guard budget > 0 else { break }
            expanded.append(expand(value, path: path, depth: depth, budget: &budget))
        }
        return expanded
    }

    private struct Statement {
        private let sourceBytes: Substring.UTF8View
        private var input: Substring.UTF8View.SubSequence

        init(_ line: Substring) {
            sourceBytes = line.utf8
            input = sourceBytes[...]
        }

        mutating func parse() -> (String, Expression)? {
            guard let name = identifier(), consume("="), let value = expression(depth: 0) else { return nil }
            skipSpace()
            guard input.isEmpty || input.starts(with: "//".utf8) else { return nil }
            return (name, value)
        }

        private mutating func expression(depth: Int) -> Expression? {
            guard depth < 24 else { return nil }
            skipSpace()
            guard let first = input.first else { return nil }
            switch first {
            case UInt8(ascii: "\""):
                return string().map(Expression.text)
            case UInt8(ascii: "["):
                input.removeFirst()
                return sequence(ending: "]", depth: depth).map(Expression.list)
            case UInt8(ascii: "-"), 48...57:
                let literal = take { (48...57).contains($0) || "-+.Ee".utf8.contains($0) }
                guard let value = Double(literal), value.isFinite else { return nil }
                return .number(value)
            default:
                let isAction = consume("@")
                guard let name = identifier() else { return nil }
                if consume("(") {
                    guard let args = sequence(ending: ")", depth: depth) else { return nil }
                    return .call(isAction ? "@" + name : name, args)
                }
                guard !isAction else { return nil }
                return name == "null" ? .null : .reference(name)
            }
        }

        private mutating func sequence(ending: Unicode.Scalar, depth: Int) -> [Expression]? {
            var values: [Expression] = []
            if consume(ending) { return values }
            repeat {
                guard let value = expression(depth: depth + 1) else { return nil }
                values.append(value)
                if consume(ending) { return values }
            } while consume(",")
            return nil
        }

        private mutating func string() -> String? {
            let start = input.startIndex
            input.removeFirst()
            while let byte = input.popFirst() {
                if byte == UInt8(ascii: "\\") {
                    guard input.popFirst() != nil else { return nil }
                } else if byte == UInt8(ascii: "\"") {
                    let literal = Data(sourceBytes[start..<input.startIndex])
                    return try? JSONDecoder().decode(String.self, from: literal)
                }
            }
            return nil
        }

        private mutating func identifier() -> String? {
            skipSpace()
            guard let byte = input.first, Self.isIdentifierStart(byte) else { return nil }
            return take { Self.isIdentifierStart($0) || (48...57).contains($0) }
        }

        private static func isIdentifierStart(_ byte: UInt8) -> Bool {
            (65...90).contains(byte) || (97...122).contains(byte) || byte == UInt8(ascii: "_")
        }

        private mutating func consume(_ character: Unicode.Scalar) -> Bool {
            skipSpace()
            guard input.first == UInt8(ascii: character) else { return false }
            input.removeFirst()
            return true
        }

        private mutating func skipSpace() {
            while input.first == UInt8(ascii: " ") || input.first == UInt8(ascii: "\t") { input.removeFirst() }
        }

        private mutating func take(while predicate: (UInt8) -> Bool) -> String {
            let prefix = input.prefix(while: predicate)
            input = input[prefix.endIndex...]
            return String(decoding: prefix, as: UTF8.self)
        }
    }
}
