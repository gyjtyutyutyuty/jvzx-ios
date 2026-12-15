import Foundation
#if canImport(Combine)
import Combine
#endif

struct DumpChange: Identifiable {
    let id = UUID()
    let path: String
    let oldValue: String
    let newValue: String
}

struct ApplyReport {
    var applied: Int
    var warnings: [String]
}

/// Sesión de edición de un objeto: mantiene el volcado original, el actual,
/// el historial de deshacer y la validación de tipos.
@MainActor
final class ObjectEditSession: ObservableObject {

    let object: AssetObject
    let tree: TypeTreeNode
    let littleEndian: Bool
    let originalBytes: [UInt8]
    let typeSignature: String

    @Published private(set) var currentBytes: [UInt8]
    @Published private(set) var undoDepth: Int = 0
    @Published private(set) var changes: [DumpChange] = []
    /// true si volcar y reconstruir sin cambios reproduce el objeto byte a
    /// byte. Si es false, aplicar ediciones podría corromper campos que el
    /// TypeTree no describe, y la app lo advierte en vez de arriesgarse.
    let roundTripSafe: Bool
    let roundTripNote: String?

    private var undoStack: [[UInt8]] = []
    private let originalDump: DumpNode

    init(object: AssetObject, tree: TypeTreeNode, body: [UInt8], littleEndian: Bool) throws {
        self.object = object
        self.tree = tree
        self.littleEndian = littleEndian
        self.originalBytes = body
        self.currentBytes = body
        self.typeSignature = TypeTreeReader.signature(of: tree)

        let dump = try TypeTreeCoding.readObject(tree: tree, data: body, littleEndian: littleEndian).root
        self.originalDump = dump

        let rebuilt = try TypeTreeCoding.writeObject(tree: tree, root: dump.copy(), littleEndian: littleEndian)
        if rebuilt == body {
            self.roundTripSafe = true
            self.roundTripNote = nil
        } else {
            self.roundTripSafe = false
            self.roundTripNote =
                "Este objeto no se reconstruye byte a byte desde su TypeTree "
                + "(\(body.count) bytes originales, \(rebuilt.count) reconstruidos). "
                + "Puede contener datos que el árbol no describe; la app bloquea la aplicación "
                + "de cambios para no corromper el recurso."
        }
    }

    var isModified: Bool { currentBytes != originalBytes }

    var dump: DumpNode {
        (try? TypeTreeCoding.readObject(tree: tree, data: currentBytes, littleEndian: littleEndian).root)
            ?? originalDump
    }

    func document(format: DumpFormat) -> DumpDocument {
        DumpDocument(pathID: object.pathID,
                     classID: object.classID,
                     typeName: object.typeName,
                     typeSignature: typeSignature,
                     containerPath: object.containerPath,
                     unityVersion: "",
                     root: dump)
    }

    func text(format: DumpFormat) -> String {
        document(format: format).encoded(as: format)
    }

    // MARK: Aplicar

    func apply(text: String, format: DumpFormat) throws -> ApplyReport {
        guard roundTripSafe else {
            throw UnityError.unsupported(roundTripNote ?? "El objeto no se puede reconstruir con seguridad")
        }
        let parsed = try DumpDocument.parse(text, format: format)

        if let signature = parsed.typeSignature, signature != typeSignature {
            throw UnityError.schemaMismatch(
                "El volcado pertenece a otro esquema (se esperaba \(typeSignature.prefix(12))…, llegó \(signature.prefix(12))…).")
        }
        if let classID = parsed.classID, classID != object.classID {
            throw UnityError.schemaMismatch("El volcado declara ClassID \(classID) y el objeto es \(object.classID).")
        }
        if let pathID = parsed.pathID, pathID != object.pathID {
            throw UnityError.schemaMismatch("El volcado declara PathID \(pathID) y el objeto es \(object.pathID).")
        }

        let working = dump
        var known = Set<String>()
        var applied = 0
        var warnings: [String] = []

        for node in working.flattened() {
            guard let expected = node.value else { continue }
            known.insert(node.path)
            guard let incoming = parsed.values[node.path] else { continue }
            node.value = try coerce(incoming, expected: expected, node: node)
            applied += 1
        }

        let unknown = parsed.values.keys.filter { !known.contains($0) }
        if !unknown.isEmpty {
            warnings.append("\(unknown.count) campo(s) del volcado no existen en el esquema actual: "
                            + unknown.prefix(5).joined(separator: ", "))
        }
        for path in parsed.unknownPaths.prefix(5) {
            warnings.append("Valor no reconocido en '\(path)'")
        }

        let bytes = try TypeTreeCoding.writeObject(tree: tree, root: working, littleEndian: littleEndian)
        if bytes != currentBytes {
            undoStack.append(currentBytes)
            if undoStack.count > 50 { undoStack.removeFirst() }
        }
        currentBytes = bytes
        undoDepth = undoStack.count
        changes = computeChanges()
        return ApplyReport(applied: applied, warnings: warnings)
    }

    private func coerce(_ incoming: DumpScalar, expected: DumpScalar, node: DumpNode) throws -> DumpScalar {
        switch (expected, incoming) {
        case (.integer, .integer(let value)):
            return .integer(value)
        case (.integer, .unsigned(let value)):
            guard value <= UInt64(Int64.max) else {
                throw UnityError.typeMismatch("'\(node.path)': \(value) no cabe en un entero con signo")
            }
            return .integer(Int64(value))
        case (.integer, .floating(let value)):
            guard value == value.rounded() else {
                throw UnityError.typeMismatch("'\(node.path)': se esperaba un entero y llegó \(value)")
            }
            return .integer(Int64(value))
        case (.unsigned, .unsigned(let value)):
            return .unsigned(value)
        case (.unsigned, .integer(let value)):
            guard value >= 0 else {
                throw UnityError.typeMismatch("'\(node.path)': se esperaba un entero sin signo y llegó \(value)")
            }
            return .unsigned(UInt64(value))
        case (.floating, .floating(let value)):
            return .floating(value)
        case (.floating, .integer(let value)):
            return .floating(Double(value))
        case (.boolean, .boolean(let value)):
            return .boolean(value)
        case (.text, .text(let value)):
            return .text(value)
        case (.blob, .blob(let value)):
            return .blob(value)
        case (.count(let current), .integer(let value)):
            guard Int64(current) == value else {
                throw UnityError.schemaMismatch(
                    "'\(node.path)': no se permite cambiar el número de elementos (\(current) → \(value)). "
                    + "Edita los elementos existentes o modifica la estructura con la herramienta original de Unity.")
            }
            return .count(current)
        case (.count(let current), .unsigned(let value)):
            guard UInt64(current) == value else {
                throw UnityError.schemaMismatch(
                    "'\(node.path)': no se permite cambiar el número de elementos (\(current) → \(value)).")
            }
            return .count(current)
        case (.count(let current), .count(let incoming)):
            guard current == incoming else {
                throw UnityError.schemaMismatch(
                    "'\(node.path)': no se permite cambiar el número de elementos (\(current) → \(incoming)). "
                    + "Edita los elementos existentes o modifica la estructura con la herramienta original de Unity.")
            }
            return .count(current)
        default:
            throw UnityError.typeMismatch("'\(node.path)': el tipo del volcado no coincide con el del esquema (\(node.type))")
        }
    }

    // MARK: Deshacer / restaurar

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        currentBytes = previous
        undoDepth = undoStack.count
        changes = computeChanges()
    }

    func restoreOriginal() {
        if currentBytes != originalBytes {
            undoStack.append(currentBytes)
        }
        currentBytes = originalBytes
        undoDepth = undoStack.count
        changes = computeChanges()
    }

    private func computeChanges() -> [DumpChange] {
        guard currentBytes != originalBytes else { return [] }
        guard let current = try? TypeTreeCoding.readObject(tree: tree, data: currentBytes,
                                                           littleEndian: littleEndian).root else { return [] }
        var result: [DumpChange] = []
        let originalNodes = originalDump.flattened()
        let currentNodes = Dictionary(uniqueKeysWithValues: current.flattened().map { ($0.path, $0) })
        for node in originalNodes {
            guard let oldValue = node.value else { continue }
            guard let updated = currentNodes[node.path], let newValue = updated.value else { continue }
            if oldValue.displayText != newValue.displayText {
                result.append(DumpChange(path: node.path, oldValue: oldValue.displayText,
                                         newValue: newValue.displayText))
            }
        }
        return result
    }
}
