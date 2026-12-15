import Foundation

/// Lectura y escritura genéricas de un objeto serializado guiadas por su
/// TypeTree. No hay tipos "hardcodeados": cualquier clase cuyo árbol esté
/// presente se puede volcar y reconstruir.
enum TypeTreeCoding {

    struct ReadResult {
        let root: DumpNode
        let consumed: Int
    }

    static let maxArrayElements = 5_000_000

    // MARK: Lectura

    static func readObject(tree: TypeTreeNode, data: [UInt8], littleEndian: Bool) throws -> ReadResult {
        var reader = ByteReader(data, offset: 0, littleEndian: littleEndian)
        let rootPath = tree.name.isEmpty ? tree.type : tree.name
        let root = try readNode(tree, path: rootPath, name: nil, reader: &reader, depth: 0)
        return ReadResult(root: root, consumed: reader.offset)
    }

    private static func readNode(_ tree: TypeTreeNode, path: String, name: String?,
                                 reader: inout ByteReader, depth: Int) throws -> DumpNode {
        guard depth < 64 else {
            throw UnityError.invalidFormat("TypeTree con profundidad excesiva en '\(path)'")
        }
        let node = DumpNode(type: tree.type, name: name ?? tree.name, path: path)
        let start = reader.offset

        if let primitive = UnityPrimitive.spec(for: tree.type) {
            node.value = try readPrimitive(primitive, reader: &reader)
        } else if tree.type == "string" {
            node.value = .text(try reader.cString())
            reader.align(4)
        } else if tree.type == "TypelessData" {
            let length = Int(try reader.i32())
            guard length >= 0, length <= reader.remaining else {
                throw UnityError.truncated(offset: reader.offset, needed: length)
            }
            node.value = .blob(Data(try reader.read(length)))
        } else if tree.isArray {
            let count = Int(try reader.i32())
            guard count >= 0, count <= maxArrayElements else {
                throw UnityError.invalidFormat("Array con \(count) elementos en '\(path)'")
            }
            node.value = .count(count)
            if let element = tree.arrayDataElement {
                for index in 0..<count {
                    let child = try readNode(element, path: "\(path)/[\(index)]", name: "[\(index)]",
                                             reader: &reader, depth: depth + 1)
                    node.children.append(child)
                    if element.requiresAlignment { reader.align(4) }
                }
            }
        } else if tree.type == "vector" {
            // Contenedor sin contador: se leen elementos hasta agotar el buffer.
            if let element = tree.children.first {
                var index = 0
                while reader.remaining > 0 && index < maxArrayElements {
                    let before = reader.offset
                    let child = try readNode(element, path: "\(path)/[\(index)]", name: "[\(index)]",
                                             reader: &reader, depth: depth + 1)
                    node.children.append(child)
                    index += 1
                    if element.requiresAlignment { reader.align(4) }
                    if reader.offset <= before { break }
                }
            }
        } else {
            for child in tree.children {
                let childPath = path.isEmpty ? child.name : "\(path)/\(child.name)"
                node.children.append(try readNode(child, path: childPath, name: nil, reader: &reader, depth: depth + 1))
            }
        }

        node.byteOffset = start
        node.byteSize = reader.offset - start
        if tree.requiresAlignment { reader.align(4) }
        return node
    }

    private static func readPrimitive(_ primitive: UnityPrimitive, reader: inout ByteReader) throws -> DumpScalar {
        switch primitive.format {
        case "i8": return .integer(Int64(Int8(bitPattern: try reader.u8())))
        case "u8": return .unsigned(UInt64(try reader.u8()))
        case "bool": return .boolean(try reader.u8() != 0)
        case "i16": return .integer(Int64(Int16(bitPattern: try reader.u16())))
        case "u16": return .unsigned(UInt64(try reader.u16()))
        case "i32": return .integer(Int64(try reader.i32()))
        case "u32": return .unsigned(UInt64(try reader.u32()))
        case "i64": return .integer(try reader.i64())
        case "u64": return .unsigned(try reader.u64())
        case "f32": return .floating(Double(try reader.f32()))
        case "f64": return .floating(try reader.f64())
        default:
            throw UnityError.unsupported("Primitivo desconocido \(primitive.format)")
        }
    }

    // MARK: Escritura

    static func writeObject(tree: TypeTreeNode, root: DumpNode, littleEndian: Bool) throws -> [UInt8] {
        var writer = ByteWriter(littleEndian: littleEndian)
        try writeNode(tree, dump: root, writer: &writer, depth: 0)
        return writer.bytes
    }

    private static func writeNode(_ tree: TypeTreeNode, dump: DumpNode,
                                  writer: inout ByteWriter, depth: Int) throws {
        guard depth < 64 else {
            throw UnityError.invalidFormat("TypeTree con profundidad excesiva al escribir")
        }

        if let primitive = UnityPrimitive.spec(for: tree.type) {
            guard let value = dump.value else {
                throw UnityError.typeMismatch("Falta el valor de '\(dump.path)' (\(tree.type))")
            }
            try writePrimitive(primitive, value: value, path: dump.path, writer: &writer)
        } else if tree.type == "string" {
            var text = ""
            if case .text(let value)? = dump.value { text = value }
            writer.cString(text)
            writer.align(4)
        } else if tree.type == "TypelessData" {
            var blob = Data()
            if case .blob(let value)? = dump.value { blob = value }
            writer.i32(Int32(blob.count))
            writer.append(blob)
        } else if tree.isArray {
            guard let element = tree.arrayDataElement else {
                throw UnityError.invalidFormat("Array sin tipo de elemento en '\(dump.path)'")
            }
            writer.i32(Int32(dump.children.count))
            for child in dump.children {
                try writeNode(element, dump: child, writer: &writer, depth: depth + 1)
                if element.requiresAlignment { writer.align(4) }
            }
        } else if tree.type == "vector" {
            guard let element = tree.children.first else { return }
            for child in dump.children {
                try writeNode(element, dump: child, writer: &writer, depth: depth + 1)
                if element.requiresAlignment { writer.align(4) }
            }
        } else {
            for (index, childTree) in tree.children.enumerated() {
                let dumpChild: DumpNode
                if index < dump.children.count {
                    dumpChild = dump.children[index]
                } else {
                    dumpChild = DumpNode(type: childTree.type, name: childTree.name, path: dump.path + "/" + childTree.name)
                    dumpChild.value = defaultValue(for: childTree)
                }
                try writeNode(childTree, dump: dumpChild, writer: &writer, depth: depth + 1)
            }
        }

        if tree.requiresAlignment { writer.align(4) }
    }

    private static func writePrimitive(_ primitive: UnityPrimitive, value: DumpScalar,
                                       path: String, writer: inout ByteWriter) throws {
        let number: Double
        let signed: Int64
        let unsigned: UInt64
        let flag: Bool

        switch value {
        case .integer(let v): signed = v; unsigned = UInt64(bitPattern: v); number = Double(v); flag = v != 0
        case .unsigned(let v): signed = Int64(bitPattern: v); unsigned = v; number = Double(v); flag = v != 0
        case .floating(let v): signed = Int64(v); unsigned = UInt64(max(0, v)); number = v; flag = v != 0
        case .boolean(let v): signed = v ? 1 : 0; unsigned = v ? 1 : 0; number = v ? 1 : 0; flag = v
        case .count(let v): signed = Int64(v); unsigned = UInt64(v); number = Double(v); flag = v != 0
        case .text(let v):
            throw UnityError.typeMismatch("'\(path)' es \(primitive.format) pero el volcado aporta texto \"\(v)\"")
        case .blob:
            throw UnityError.typeMismatch("'\(path)' es \(primitive.format) pero el volcado aporta binario")
        }

        switch primitive.format {
        case "i8":
            guard signed >= -128, signed <= 127 else { throw rangeError(path, primitive) }
            writer.u8(UInt8(bitPattern: Int8(signed)))
        case "u8":
            guard unsigned <= 255 else { throw rangeError(path, primitive) }
            writer.u8(UInt8(unsigned))
        case "bool":
            writer.u8(flag ? 1 : 0)
        case "i16":
            guard signed >= -32768, signed <= 32767 else { throw rangeError(path, primitive) }
            writer.u16(UInt16(bitPattern: Int16(signed)))
        case "u16":
            guard unsigned <= 65535 else { throw rangeError(path, primitive) }
            writer.u16(UInt16(unsigned))
        case "i32":
            guard signed >= Int64(Int32.min), signed <= Int64(Int32.max) else { throw rangeError(path, primitive) }
            writer.i32(Int32(signed))
        case "u32":
            guard unsigned <= UInt64(UInt32.max) else { throw rangeError(path, primitive) }
            writer.u32(UInt32(unsigned))
        case "i64":
            writer.i64(signed)
        case "u64":
            writer.u64(unsigned)
        case "f32":
            writer.f32(Float(number))
        case "f64":
            writer.f64(number)
        default:
            throw UnityError.unsupported("Primitivo desconocido \(primitive.format)")
        }
    }

    private static func rangeError(_ path: String, _ primitive: UnityPrimitive) -> UnityError {
        .typeMismatch("El valor de '\(path)' está fuera del rango de \(primitive.format)")
    }

    private static func defaultValue(for tree: TypeTreeNode) -> DumpScalar? {
        if let primitive = UnityPrimitive.spec(for: tree.type) {
            return primitive.isFloat ? .floating(0) : (primitive.isSigned ? .integer(0) : .unsigned(0))
        }
        if tree.type == "string" { return .text("") }
        if tree.type == "TypelessData" { return .blob(Data()) }
        if tree.isArray { return .count(0) }
        return nil
    }

    // MARK: Nombre del objeto

    /// Extrae sólo `m_Name` sin materializar el objeto completo en memoria
    /// de valores (recorre la estructura y descarta todo lo demás).
    static func objectName(tree: TypeTreeNode, data: [UInt8], littleEndian: Bool) -> String? {
        var reader = ByteReader(data, offset: 0, littleEndian: littleEndian)
        var result: String?
        var depth = 0

        func walk(_ node: TypeTreeNode) throws {
            if depth > 64 { throw UnityError.invalidFormat("profundidad") }
            depth += 1
            defer { depth -= 1 }

            if node.type == "string" {
                let value = try reader.cString()
                reader.align(4)
                if node.name == "m_Name" && result == nil { result = value }
                return
            }
            if let primitive = UnityPrimitive.spec(for: node.type) {
                try reader.skip(primitive.size)
                if node.requiresAlignment { reader.align(4) }
                return
            }
            if node.type == "TypelessData" {
                let length = Int(try reader.i32())
                guard length >= 0 else { throw UnityError.invalidFormat("blob negativo") }
                try reader.skip(length)
                return
            }
            if node.isArray {
                let count = Int(try reader.i32())
                guard count >= 0, count <= maxArrayElements, let element = node.arrayDataElement else { return }
                for _ in 0..<count {
                    try walk(element)
                    if element.requiresAlignment { reader.align(4) }
                }
                if node.requiresAlignment { reader.align(4) }
                return
            }
            if node.type == "vector" {
                if let element = node.children.first {
                    var index = 0
                    while reader.remaining > 0 && index < maxArrayElements {
                        let before = reader.offset
                        try walk(element)
                        index += 1
                        if reader.offset <= before { break }
                    }
                }
                return
            }
            for child in node.children { try walk(child) }
            if node.requiresAlignment { reader.align(4) }
        }

        do {
            try walk(tree)
            return result
        } catch {
            return nil
        }
    }
}
