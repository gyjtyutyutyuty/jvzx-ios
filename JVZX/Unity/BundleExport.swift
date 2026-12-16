import Foundation

struct VerificationReport {
    var ok: Bool = false
    var checkedObjects: Int = 0
    var issues: [String] = []

    var summary: String {
        if ok {
            return "Verificado: \(checkedObjects) objeto(s) releídos del archivo exportado con los mismos datos."
        }
        return "La verificación encontró \(issues.count) problema(s)."
    }
}

struct ExportReport {
    var url: URL
    var compression: CompressionType
    var originalSize: Int
    var exportedSize: Int
    var verification: VerificationReport
    var notes: [String]
    var convertedFromLegacy: Bool
    var duration: TimeInterval

    var byteDifference: Int { exportedSize - originalSize }

    var differenceLabel: String {
        let sign = byteDifference > 0 ? "+" : ""
        return "\(sign)\(byteDifference) bytes"
    }
}

enum BundleExporter {

    struct Prepared {
        var bytes: [UInt8]
        var nodeSizes: [(path: String, original: Int, exported: Int)]
        var expectedBodies: [String: [UInt8]]
        var convertedFromLegacy: Bool
        var notes: [String]
    }

    /// Reconstruye el bundle en memoria con las ediciones aplicadas.
    static func prepare(document: AssetDocument, compression: CompressionType?,
                        progress: ((Double) -> Void)? = nil) throws -> Prepared {
        var notes: [String] = []
        var newNodes: [BundleNode] = []
        var nodeSizes: [(String, Int, Int)] = []
        var expected: [String: [UInt8]] = [:]

        for (index, node) in document.bundle.nodes.enumerated() {
            let copy = BundleNode()
            copy.path = node.path
            copy.flags = node.flags

            if let file = document.file(forNode: index) {
                let containerIndex = document.containerIndex(forNode: index)
                var bodies: [Int64: [UInt8]] = [:]
                for object in document.objects where object.containerIndex == containerIndex {
                    if let edited = document.edits[object.id] {
                        bodies[object.pathID] = edited
                        expected[object.id] = edited
                    } else if let entry = file.objects.first(where: { $0.pathID == object.pathID }) {
                        expected[object.id] = file.body(of: entry)
                    }
                }
                copy.data = try file.rebuild(bodies: bodies)
            } else {
                copy.data = node.data
                notes.append("El nodo '\(node.path)' no es un SerializedFile editable y se copió sin cambios.")
            }
            nodeSizes.append((node.path, node.data.count, copy.data.count))
            newNodes.append(copy)
            progress?(0.3 * Double(index + 1) / Double(max(document.bundle.nodes.count, 1)))
        }

        let rebuilt = UnityBundle()
        rebuilt.signature = "UnityFS"
        rebuilt.version = max(document.bundle.version, 7)
        rebuilt.unityVersion = document.bundle.unityVersion
        rebuilt.unityRevision = document.bundle.unityRevision
        rebuilt.flags = document.bundle.flags
        rebuilt.nodes = newNodes

        let converted = document.bundle.isLegacy
        if converted {
            notes.append("El contenedor original era \(document.bundle.signature) y se ha regenerado como UnityFS "
                         + "para poder aplicar los modos de compresión.")
        }

        if document.bundle.isBareSerializedFile {
            notes.append("El archivo es un SerializedFile suelto (.assets): se exporta reconstruido, "
                         + "sin contenedor UnityFS añadido.")
            let bytes = newNodes.first?.data ?? []
            return Prepared(bytes: bytes, nodeSizes: nodeSizes, expectedBodies: expected,
                            convertedFromLegacy: false, notes: notes)
        }

        let effective = compression ?? document.bundle.compression
        if compression == nil {
            notes.append("Se conserva la compresión original del contenedor "
                         + "(\(document.bundle.compression.displayName) en la cabecera, "
                         + "\(document.bundle.blocks.isEmpty ? 0 : document.bundle.blocks.filter { $0.compression != document.bundle.compression }.count) bloque(s) con otra compresión).")
        }
        let bytes = try UnityBundle.serialize(rebuilt, compression: effective,
                                              preserveOriginal: compression == nil) { value in
            progress?(0.3 + 0.5 * value)
        }

        return Prepared(bytes: bytes, nodeSizes: nodeSizes, expectedBodies: expected,
                        convertedFromLegacy: converted, notes: notes)
    }

    static func export(document: AssetDocument, compression: CompressionType?,
                       to directory: URL, fileName: String,
                       progress: ((Double) -> Void)? = nil) throws -> ExportReport {
        let start = Date()
        let prepared = try prepare(document: document, compression: compression, progress: progress)

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(fileName)
        do {
            try Data(prepared.bytes).write(to: destination, options: .atomic)
        } catch {
            throw UnityError.io(error.localizedDescription)
        }

        progress?(0.85)
        let verification = try verify(fileAt: destination, expected: prepared.expectedBodies,
                                      objectCount: document.objects.count)

        // Copia de seguridad del original junto al exportado (nunca se
        // sobrescribe el bundle de entrada).
        let backupName = fileName + ".original"
        let backup = directory.appendingPathComponent(backupName)
        if !FileManager.default.fileExists(atPath: backup.path) {
            if let source = try? Data(contentsOf: document.url) {
                try? source.write(to: backup)
            }
        }
        progress?(1.0)

        return ExportReport(url: destination,
                            compression: compression ?? document.bundle.compression,
                            originalSize: (try? Data(contentsOf: document.url).count) ?? 0,
                            exportedSize: prepared.bytes.count,
                            verification: verification,
                            notes: prepared.notes,
                            convertedFromLegacy: prepared.convertedFromLegacy,
                            duration: Date().timeIntervalSince(start))
    }

    /// Vuelve a leer el archivo escrito y compara objeto por objeto.
    static func verify(fileAt url: URL, expected: [String: [UInt8]], objectCount: Int) throws -> VerificationReport {
        var report = VerificationReport()
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            report.issues.append("No se pudo releer el archivo exportado: \(error.localizedDescription)")
            return report
        }
        let bytes = [UInt8](data)

        let bundle: UnityBundle
        do {
            bundle = try UnityBundle.read(bytes)
        } catch {
            report.issues.append("El archivo exportado no se puede volver a abrir: \(error.localizedDescription)")
            return report
        }

        var seen = 0
        for (index, node) in bundle.nodes.enumerated() {
            guard let file = try? SerializedFile.read(node.data) else {
                report.issues.append("El nodo \(index) ('\(node.path)') no contiene un SerializedFile válido.")
                continue
            }
            for entry in file.objects {
                seen += 1
                let identifier = "\(node.path)#\(entry.pathID)"
                guard let reference = expected[identifier] else { continue }
                let body = file.body(of: entry)
                if body != reference {
                    report.issues.append(
                        "El objeto \(identifier) difiere tras la reexportación "
                        + "(\(body.count) bytes leídos, \(reference.count) esperados).")
                }
            }
        }

        if objectCount > 0, seen != objectCount {
            report.issues.append("Se esperaban \(objectCount) objetos y se releyeron \(seen).")
        }
        report.checkedObjects = seen
        report.ok = report.issues.isEmpty
        return report
    }
}
