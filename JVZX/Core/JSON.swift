import Foundation

/// Valor JSON con orden de claves preservado (Foundation no lo garantiza,
/// y los volcados deben ser estables byte a byte para poder compararlos).
indirect enum JSONValue {
    case string(String)
    case number(String)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([(String, JSONValue)])
}

enum JSONWriter {

    static func encode(_ value: JSONValue, pretty: Bool = true) -> String {
        var output = ""
        write(value, into: &output, indent: 0, pretty: pretty)
        return output
    }

    private static func write(_ value: JSONValue, into output: inout String, indent: Int, pretty: Bool) {
        let pad = pretty ? String(repeating: "  ", count: indent) : ""
        let padInner = pretty ? String(repeating: "  ", count: indent + 1) : ""
        switch value {
        case .string(let text):
            output += quote(text)
        case .number(let text):
            output += text
        case .bool(let flag):
            output += flag ? "true" : "false"
        case .null:
            output += "null"
        case .array(let items):
            if items.isEmpty { output += "[]"; return }
            output += "[\n"
            for (index, item) in items.enumerated() {
                output += padInner
                write(item, into: &output, indent: indent + 1, pretty: pretty)
                if index < items.count - 1 { output += "," }
                output += "\n"
            }
            output += pad + "]"
        case .object(let pairs):
            if pairs.isEmpty { output += "{}"; return }
            output += "{\n"
            for (index, pair) in pairs.enumerated() {
                output += padInner + quote(pair.0) + (pretty ? ": " : ":")
                write(pair.1, into: &output, indent: indent + 1, pretty: pretty)
                if index < pairs.count - 1 { output += "," }
                output += "\n"
            }
            output += pad + "}"
        }
    }

    private static func quote(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default:
                if scalar.value < 0x20 {
                    result += String(format: "\\u%04x", scalar.value)
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + "\""
    }
}
