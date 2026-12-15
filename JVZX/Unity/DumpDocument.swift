import Foundation

// MARK: - Valores

enum DumpScalar {
    case integer(Int64)
    case unsigned(UInt64)
    case floating(Double)
    case boolean(Bool)
    case text(String)
    case blob(Data)
    case count(Int)

    var displayText: String {
        switch self {
        case .integer(let value): return String(value)
        case .unsigned(let value): return String(value)
        case .floating(let value): return DumpScalar.formatDouble(value)
        case .boolean(let value): return value ? "true" : "false"
        case .text(let value): return "\"\(value.escapingForDump)\""
        case .blob(let data): return "base64:\(data.base64EncodedString())"
        case .count(let value): return String(value)
        }
    }

    static func formatDouble(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 {
            return String(format: "%.1f", value)
        }
        return String(format: "%.9g", value)
    }
}

extension String {
    var escapingForDump: String {
        var result = ""
        for character in self {
            switch character {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default: result.append(character)
            }
        }
        return result
    }

    var unescapingFromDump: String {
        var result = ""
        var iterator = makeIterator()
        while let character = iterator.next() {
            guard character == "\\" else { result.append(character); continue }
            guard let next = iterator.next() else { break }
            switch next {
            case "n": result.append("\n")
            case "r": result.append("\r")
            case "t": result.append("\t")
            case "\\": result.append("\\")
            case "\"": result.append("\"")
            default: result.append(next)
            }
        }
        return result
    }
}

// MARK: - Árbol de volcado

final class DumpNode {
    let type: String
    let name: String
    var path: String
    var value: DumpScalar?
    var byteOffset: Int = 0
    var byteSize: Int = 0
    var children: [DumpNode] = []

    init(type: String, name: String, path: String) {
        self.type = type
        self.name = name
        self.path = path
    }

    var isLeaf: Bool { children.isEmpty }

    func copy() -> DumpNode {
        let node = DumpNode(type: type, name: name, path: path)
        node.value = value
        node.byteOffset = byteOffset
        node.byteSize = byteSize
        node.children = children.map { $0.copy() }
        return node
    }

    func node(atPath target: String) -> DumpNode? {
        if path == target { return self }
        for child in children {
            if let found = child.node(atPath: target) { return found }
        }
        return nil
    }

    func flattened() -> [DumpNode] {
        var result: [DumpNode] = [self]
        for child in children { result.append(contentsOf: child.flattened()) }
        return result
    }
}

// MARK: - Documento de volcado

enum DumpFormat: String, CaseIterable, Identifiable {
    case json
    case text

    var id: String { rawValue }
    var displayName: String { self == .json ? "JSON" : "TXT" }
    var fileExtension: String { self == .json ? "json" : "txt" }
}

struct DumpDocument {
    static let formatIdentifier = "JVZX-DUMP-1"

    var pathID: Int64
    var classID: Int
    var typeName: String
    var typeSignature: String
    var containerPath: String
    var unityVersion: String
    var root: DumpNode

    // MARK: Serialización

    func encoded(as format: DumpFormat) -> String {
        switch format {
        case .json: return jsonText()
        case .text: return plainText()
        }
    }

    private func headerObject() -> [(String, JSONValue)] {
        [
            ("format", .string(DumpDocument.formatIdentifier)),
            ("pathID", .number(String(pathID))),
            ("classID", .number(String(classID))),
            ("type", .string(typeName)),
            ("typeSignature", .string(typeSignature)),
            ("container", .string(containerPath)),
            ("unityVersion", .string(unityVersion))
        ]
    }

    private func rootJSON(_ node: DumpNode) -> JSONValue {
        var pairs: [(String, JSONValue)] = [
            ("type", .string(node.type)),
            ("name", .string(node.name))
        ]
        if let value = node.value {
            switch value {
            case .integer(let v): pairs.append(("value", .number(String(v))))
            case .unsigned(let v): pairs.append(("value", .number(String(v))))
            case .floating(let v): pairs.append(("value", .number(String(format: "%.17g", v))))
            case .boolean(let v): pairs.append(("value", .bool(v)))
            case .text(let v): pairs.append(("value", .string(v)))
            case .blob(let v): pairs.append(("value", .string("base64:" + v.base64EncodedString())))
            case .count(let v): pairs.append(("value", .number(String(v))))
            }
        }
        if !node.children.isEmpty {
            pairs.append(("children", .array(node.children.map { rootJSON($0) })))
        }
        return .object(pairs)
    }

    func jsonText() -> String {
        let document = JSONValue.object(headerObject() + [("root", rootJSON(root))])
        return JSONWriter.encode(document, pretty: true)
    }

    func plainText() -> String {
        var lines: [String] = []
        lines.append("# \(DumpDocument.formatIdentifier)")
        lines.append("# pathID=\(pathID) classID=\(classID) type=\(typeName)")
        lines.append("# typeSignature=\(typeSignature)")
        lines.append("# container=\(containerPath)")
        lines.append("# unityVersion=\(unityVersion)")
        lines.append("# formato: ruta = valor   (texto entre comillas, binario en base64:)")
        lines.append("")
        func walk(_ node: DumpNode, depth: Int) {
            let pad = String(repeating: "  ", count: depth)
            if let value = node.value {
                lines.append("\(pad)\(node.path) = \(value.displayText)")
            } else if node.children.isEmpty {
                lines.append("\(pad)\(node.path) = #\(node.type)")
            }
            for child in node.children { walk(child, depth: depth + 1) }
        }
        walk(root, depth: 0)
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Importación

    struct Parsed {
        var typeSignature: String?
        var pathID: Int64?
        var classID: Int?
        var values: [String: DumpScalar]
        var unknownPaths: [String]
    }

    static func parse(_ text: String, format: DumpFormat) throws -> Parsed {
        switch format {
        case .json: return try parseJSON(text)
        case .text: return try parseText(text)
        }
    }

    private static func parseText(_ text: String) throws -> Parsed {
        var values: [String: DumpScalar] = [:]
        var signature: String?
        var pathID: Int64?
        var classID: Int?
        var sawHeader = false

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                let header = line.dropFirst().trimmingCharacters(in: .whitespaces)
                if header.hasPrefix("typeSignature=") {
                    signature = String(header.dropFirst("typeSignature=".count))
                } else if header.hasPrefix("pathID=") {
                    sawHeader = true
                }
                if header.contains("classID=") {
                    if let range = header.range(of: "classID=") {
                        let tail = header[range.upperBound...]
                        let digits = tail.prefix(while: { $0.isNumber })
                        classID = Int(digits)
                    }
                }
                if header.hasPrefix("pathID=") {
                    let digits = header.dropFirst("pathID=".count).prefix(while: { $0.isNumber })
                    pathID = Int64(digits)
                }
                continue
            }
            guard let separator = line.range(of: " = ") else {
                throw UnityError.invalidFormat("Línea TXT sin ' = ': \(line)")
            }
            let path = String(line[line.startIndex..<separator.lowerBound]).trimmingCharacters(in: .whitespaces)
            let rawValue = String(line[separator.upperBound...]).trimmingCharacters(in: .whitespaces)
            if rawValue.hasPrefix("#") { continue }
            guard let scalar = parseScalar(rawValue) else {
                throw UnityError.invalidFormat("Valor no reconocido en '\(path)': \(rawValue)")
            }
            values[path] = scalar
        }

        guard sawHeader || !values.isEmpty else {
            throw UnityError.invalidFormat("El archivo TXT no parece un volcado JVZ X")
        }
        return Parsed(typeSignature: signature, pathID: pathID, classID: classID,
                      values: values, unknownPaths: [])
    }

    private static func parseScalar(_ text: String) -> DumpScalar? {
        if text.hasPrefix("\""), text.hasSuffix("\""), text.count >= 2 {
            let inner = String(text.dropFirst().dropLast())
            return .text(inner.unescapingFromDump)
        }
        if text.hasPrefix("base64:") {
            let payload = String(text.dropFirst("base64:".count))
            guard let data = Data(base64Encoded: payload) else { return nil }
            return .blob(data)
        }
        if text == "true" { return .boolean(true) }
        if text == "false" { return .boolean(false) }
        if let value = Int64(text) { return .integer(value) }
        if let value = UInt64(text) { return .unsigned(value) }
        if let value = Double(text) { return .floating(value) }
        return nil
    }

    private static func parseJSON(_ text: String) throws -> Parsed {
        guard let data = text.data(using: .utf8) else {
            throw UnityError.invalidFormat("El texto no es UTF-8 válido")
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw UnityError.invalidFormat("JSON inválido: \(error.localizedDescription)")
        }
        guard let dictionary = object as? [String: Any] else {
            throw UnityError.invalidFormat("El JSON raíz no es un objeto")
        }
        let identifier = dictionary["format"] as? String
        if let identifier, identifier != DumpDocument.formatIdentifier {
            throw UnityError.schemaMismatch("El volcado declara el formato '\(identifier)'")
        }
        var values: [String: DumpScalar] = [:]
        var unknown: [String] = []

        func walk(_ any: Any, path: String) {
            guard let node = any as? [String: Any] else { return }
            let name = node["name"] as? String ?? ""
            let type = node["type"] as? String ?? ""
            let currentPath = path.isEmpty ? name : "\(path)/\(name)"
            if let children = node["children"] as? [Any] {
                for child in children { walk(child, path: currentPath) }
            } else if let raw = node["value"] {
                if let scalar = scalar(from: raw, type: type) {
                    values[currentPath] = scalar
                } else {
                    unknown.append(currentPath)
                }
            }
        }

        if let root = dictionary["root"] as? [String: Any] {
            walk(root, path: "")
        } else {
            throw UnityError.invalidFormat("El JSON no contiene 'root'")
        }

        return Parsed(typeSignature: dictionary["typeSignature"] as? String,
                      pathID: (dictionary["pathID"] as? NSNumber)?.int64Value,
                      classID: (dictionary["classID"] as? NSNumber)?.intValue,
                      values: values,
                      unknownPaths: unknown)
    }

    private static func scalar(from raw: Any, type: String) -> DumpScalar? {
        if let string = raw as? String {
            if string.hasPrefix("base64:"), let data = Data(base64Encoded: String(string.dropFirst(7))) {
                return .blob(data)
            }
            return .text(string)
        }
        if let number = raw as? NSNumber {
            if type == "bool" { return .boolean(number.boolValue) }
            if let spec = UnityPrimitive.spec(for: type), spec.isFloat {
                return .floating(number.doubleValue)
            }
            if type == "UInt64" || type == "unsigned long long" {
                return .unsigned(number.uint64Value)
            }
            return .integer(number.int64Value)
        }
        if let flag = raw as? Bool { return .boolean(flag) }
        return nil
    }
}
