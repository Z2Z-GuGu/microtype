import Foundation

enum TomlTarget: Equatable {
    case top(String)
    case rule(index: Int, key: String)
}

/// Line-preserving TOML editing used by the settings window writeback: only the target
/// key's value token changes; key order, whitespace, blank lines, comments and all other
/// fields stay byte-identical.
enum TomlEditor {
    struct Assignment {
        let prefix: String
        let value: String
        let suffix: String
    }

    static func formatString(_ value: String) -> String {
        var result = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    result += String(format: "\\u%04X", scalar.value)
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + "\""
    }

    static func formatDouble(_ value: Double) -> String {
        String(value)
    }

    static func isHeader(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("[")
    }

    static func ruleBlocks(_ lines: [String]) -> [(header: Int, end: Int)] {
        var blocks: [(Int, Int)] = []
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("[[rule]]") else { continue }
            var end = lines.count
            var cursor = index + 1
            while cursor < lines.count {
                if isHeader(lines[cursor]) {
                    end = cursor
                    break
                }
                cursor += 1
            }
            blocks.append((index, end))
        }
        return blocks
    }

    static func parseAssignment(_ line: String, key: String) -> Assignment? {
        let chars = Array(line)
        var cursor = 0
        while cursor < chars.count, chars[cursor] == " " || chars[cursor] == "\t" { cursor += 1 }
        let keyStart = cursor
        while cursor < chars.count, isKeyCharacter(chars[cursor]) { cursor += 1 }
        let foundKey = String(chars[keyStart..<cursor])
        guard foundKey == key else { return nil }
        while cursor < chars.count, chars[cursor] == " " || chars[cursor] == "\t" { cursor += 1 }
        guard cursor < chars.count, chars[cursor] == "=" else { return nil }
        cursor += 1
        while cursor < chars.count, chars[cursor] == " " || chars[cursor] == "\t" { cursor += 1 }
        let valueStart = cursor
        if cursor < chars.count, chars[cursor] == "\"" {
            cursor += 1
            while cursor < chars.count {
                let ch = chars[cursor]
                if ch == "\\" {
                    cursor += 2
                    continue
                }
                if ch == "\"" {
                    cursor += 1
                    break
                }
                cursor += 1
            }
        } else if cursor < chars.count, chars[cursor] == "'" {
            cursor += 1
            while cursor < chars.count, chars[cursor] != "'" { cursor += 1 }
            if cursor < chars.count { cursor += 1 }
        } else {
            while cursor < chars.count, chars[cursor] != " ", chars[cursor] != "\t", chars[cursor] != "#" {
                cursor += 1
            }
        }
        let valueEnd = min(cursor, chars.count)
        return Assignment(
            prefix: String(chars[0..<valueStart]),
            value: String(chars[valueStart..<valueEnd]),
            suffix: String(chars[valueEnd...])
        )
    }

    private static func isKeyCharacter(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_" || ch == "-"
    }

    private static func findKey(_ lines: [String], in range: Range<Int>, key: String) -> Int? {
        for index in range where parseAssignment(lines[index], key: key) != nil {
            return index
        }
        return nil
    }

    static func setValue(_ text: String, target: TomlTarget, literal: String) -> String {
        var lines = text.components(separatedBy: "\n")
        switch target {
        case .top(let key):
            let firstHeader = lines.firstIndex(where: isHeader) ?? lines.count
            if let index = findKey(lines, in: 0..<firstHeader, key: key),
               let parsed = parseAssignment(lines[index], key: key) {
                lines[index] = parsed.prefix + literal + parsed.suffix
            } else {
                var insertAt = firstHeader
                while insertAt > 0, lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty {
                    insertAt -= 1
                }
                lines.insert("\(key) = \(literal)", at: insertAt)
            }
        case .rule(let ruleIndex, let key):
            let blocks = ruleBlocks(lines)
            guard ruleIndex >= 0, ruleIndex < blocks.count else { return text }
            let block = blocks[ruleIndex]
            if let index = findKey(lines, in: block.header..<block.end, key: key),
               let parsed = parseAssignment(lines[index], key: key) {
                lines[index] = parsed.prefix + literal + parsed.suffix
            } else {
                var insertAt = block.end
                while insertAt > block.header + 1,
                      lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty {
                    insertAt -= 1
                }
                lines.insert("\(key) = \(literal)", at: insertAt)
            }
        }
        return lines.joined(separator: "\n")
    }

    static func removeValue(_ text: String, target: TomlTarget) -> String {
        var lines = text.components(separatedBy: "\n")
        let range: Range<Int>
        let key: String
        switch target {
        case .top(let topKey):
            key = topKey
            let firstHeader = lines.firstIndex(where: isHeader) ?? lines.count
            range = 0..<firstHeader
        case .rule(let ruleIndex, let ruleKey):
            key = ruleKey
            let blocks = ruleBlocks(lines)
            guard ruleIndex >= 0, ruleIndex < blocks.count else { return text }
            range = blocks[ruleIndex].header..<blocks[ruleIndex].end
        }
        guard let index = findKey(lines, in: range, key: key) else { return text }
        lines.remove(at: index)
        return lines.joined(separator: "\n")
    }

    static func appendRule(_ text: String, rule: ReplacementRule) -> String {
        var output = text
        if !output.isEmpty, !output.hasSuffix("\n") { output += "\n" }
        if !output.isEmpty, !output.hasSuffix("\n\n") { output += "\n" }
        var block = "[[rule]]\n"
        block += "stage = \(formatString(rule.stage))\n"
        if let pattern = rule.pattern {
            block += "pattern = \(formatString(pattern))\n"
        }
        if let regex = rule.regex {
            block += "regex = \(formatString(regex))\n"
        }
        block += "replace = \(formatString(rule.replace))\n"
        block += "case_sensitive = \(rule.caseSensitive)\n"
        block += "whole_word = \(rule.wholeWord)\n"
        return output + block
    }

    static func removeRule(_ text: String, index: Int) -> String {
        var lines = text.components(separatedBy: "\n")
        let blocks = ruleBlocks(lines)
        guard index >= 0, index < blocks.count else { return text }
        let block = blocks[index]
        lines.removeSubrange(block.header..<block.end)
        var output = lines.joined(separator: "\n")
        if !output.isEmpty, !output.hasSuffix("\n") { output += "\n" }
        return output
    }
}
