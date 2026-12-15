import SwiftUI

/// Resaltado de sintaxis para los volcados (JSON y TXT) y utilidades de
/// búsqueda. Se aplica línea a línea: los volcados de objetos grandes pueden
/// contener líneas de cientos de miles de caracteres (blobs en base64) y
/// renderizarlas de golpe bloquearía la interfaz.
enum DumpHighlighter {

    static let maximumLineLength = 600

    static func displayLines(for text: String) -> [String] {
        text.components(separatedBy: "\n").map { line in
            guard line.count > maximumLineLength else { return line }
            let extra = line.count - maximumLineLength
            return String(line.prefix(maximumLineLength)) + "  … (+\(extra) caracteres)"
        }
    }

    static func attributedLine(_ line: String, format: DumpFormat, query: String = "") -> AttributedString {
        var result = AttributedString()
        switch format {
        case .json: appendJSON(line, into: &result)
        case .text: appendText(line, into: &result)
        }
        if !query.isEmpty { applySearch(query, to: &result) }
        return result
    }

    // MARK: JSON

    private static func appendJSON(_ line: String, into result: inout AttributedString) {
        let characters = Array(line)
        var index = 0
        while index < characters.count {
            let character = characters[index]

            if character == "\"" {
                var cursor = index + 1
                var escaped = false
                while cursor < characters.count {
                    let current = characters[cursor]
                    if escaped {
                        escaped = false
                    } else if current == "\\" {
                        escaped = true
                    } else if current == "\"" {
                        break
                    }
                    cursor += 1
                }
                let end = min(cursor + 1, characters.count)
                let token = String(characters[index..<end])

                var probe = end
                while probe < characters.count, characters[probe] == " " { probe += 1 }
                let isKey = probe < characters.count && characters[probe] == ":"
                append(token, color: isKey ? Theme.neon : Theme.success, into: &result)
                index = end
            } else if character.isNumber || character == "-" {
                var end = index
                while end < characters.count,
                      characters[end].isNumber || "+-.eE".contains(characters[end]) { end += 1 }
                append(String(characters[index..<end]), color: Theme.warning, into: &result)
                index = end
            } else if character.isLetter {
                var end = index
                while end < characters.count, characters[end].isLetter { end += 1 }
                let word = String(characters[index..<end])
                let isLiteral = word == "true" || word == "false" || word == "null"
                append(word, color: isLiteral ? Theme.neon : Theme.text, into: &result)
                index = end
            } else {
                var end = index
                while end < characters.count,
                      !characters[end].isNumber, !characters[end].isLetter,
                      characters[end] != "\"", characters[end] != "-" { end += 1 }
                append(String(characters[index..<end]), color: Theme.textDim, into: &result)
                index = max(end, index + 1)
            }
        }
    }

    // MARK: TXT

    private static func appendText(_ line: String, into result: inout AttributedString) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("#") {
            append(line, color: Theme.textDim, into: &result)
            return
        }
        guard let separator = line.range(of: " = ") else {
            append(line, color: Theme.text, into: &result)
            return
        }
        append(String(line[line.startIndex..<separator.lowerBound]), color: Theme.neon, into: &result)
        append(" = ", color: Theme.textDim, into: &result)
        let rawValue = String(line[separator.upperBound...])
        let color: Color
        if rawValue.hasPrefix("\"") {
            color = Theme.success
        } else if rawValue.hasPrefix("base64:") {
            color = Theme.warning
        } else if rawValue == "true" || rawValue == "false" {
            color = Theme.neon
        } else if Double(rawValue) != nil {
            color = Theme.warning
        } else {
            color = Theme.text
        }
        append(rawValue, color: color, into: &result)
    }

    // MARK: Búsqueda

    private static func applySearch(_ query: String, to result: inout AttributedString) {
        guard !query.isEmpty else { return }
        var start = result.startIndex
        var guardCounter = 0
        while start < result.endIndex, guardCounter < 200 {
            guard let range = result[start...].range(of: query, options: [.caseInsensitive]) else { break }
            result[range].backgroundColor = Theme.neon.opacity(0.35)
            result[range].foregroundColor = Theme.text
            start = range.upperBound
            guardCounter += 1
        }
    }

    private static func append(_ text: String, color: Color, into result: inout AttributedString) {
        var piece = AttributedString(text)
        piece.foregroundColor = color
        result += piece
    }

    static func lineIndexes(matching query: String, in lines: [String]) -> [Int] {
        guard !query.isEmpty else { return [] }
        return lines.enumerated()
            .filter { $0.element.range(of: query, options: [.caseInsensitive]) != nil }
            .map { $0.offset }
    }
}

/// Visor de solo lectura con resaltado, numeración de líneas y búsqueda que
/// salta a cada coincidencia. Las líneas llegan ya calculadas para no volver a
/// procesar volcados grandes en cada refresco de la interfaz.
struct CodeViewerView: View {

    let lines: [String]
    let format: DumpFormat
    let query: String
    let jump: Int
    let matchLines: [Int]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        HStack(alignment: .top, spacing: 10) {
                            Text("\(index + 1)")
                                .font(Theme.monoSmall)
                                .foregroundColor(Theme.textDim.opacity(0.55))
                                .frame(width: 38, alignment: .trailing)
                            Text(DumpHighlighter.attributedLine(line, format: format, query: query))
                                .font(Theme.monoSmall)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .id(index)
                    }
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 8)
            }
            .onChange(of: jump) { _ in
                guard !matchLines.isEmpty else { return }
                let target = matchLines[((jump % matchLines.count) + matchLines.count) % matchLines.count]
                withAnimation(.easeInOut(duration: 0.2)) {
                    proxy.scrollTo(target, anchor: .center)
                }
            }
        }
        .background(Theme.background)
    }
}
