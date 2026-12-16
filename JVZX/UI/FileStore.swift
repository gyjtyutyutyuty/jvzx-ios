import Foundation
import Combine

struct LibraryEntry: Identifiable, Hashable {
    let id: URL
    var name: String { id.lastPathComponent }
    let size: Int
    let modified: Date

    /// Los volcados JSON/TXT se abren con el visor genérico; el resto se trata
    /// como contenedor de Unity (UnityFS, UnityRaw o SerializedFile suelto).
    var isJSONDump: Bool {
        let ext = id.pathExtension.lowercased()
        return ext == "json" || ext == "txt"
    }

    var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    var dateLabel: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: modified)
    }
}

enum FileStore {

    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var bundlesDirectory: URL {
        documents.appendingPathComponent("Bundles", isDirectory: true)
    }

    static var exportsDirectory: URL {
        documents.appendingPathComponent("Exports", isDirectory: true)
    }

    static func ensureDirectories() {
        for url in [bundlesDirectory, exportsDirectory] {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    /// Copia el archivo elegido en el selector de iOS a la carpeta de trabajo
    /// de la app (los enlaces del selector son temporales).
    static func importFile(from source: URL) throws -> URL {
        ensureDirectories()
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        let baseName = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension
        var destination = bundlesDirectory.appendingPathComponent(source.lastPathComponent)
        var attempt = 1
        while FileManager.default.fileExists(atPath: destination.path) {
            let name = ext.isEmpty ? "\(baseName) \(attempt)" : "\(baseName) \(attempt).\(ext)"
            destination = bundlesDirectory.appendingPathComponent(name)
            attempt += 1
        }
        do {
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            throw UnityError.io("No se pudo copiar «\(source.lastPathComponent)»: \(error.localizedDescription)")
        }
        return destination
    }

    static func entries() -> [LibraryEntry] {
        ensureDirectories()
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: bundlesDirectory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            return []
        }
        return contents.compactMap { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return LibraryEntry(id: url,
                                size: values?.fileSize ?? 0,
                                modified: values?.contentModificationDate ?? Date())
        }
        .sorted { $0.modified > $1.modified }
    }

    static func delete(_ entry: LibraryEntry) {
        try? FileManager.default.removeItem(at: entry.id)
    }
}

final class LibraryStore: ObservableObject {
    @Published private(set) var entries: [LibraryEntry] = []
    @Published var lastError: String?

    init() { refresh() }

    func refresh() {
        entries = FileStore.entries()
    }

    func importFiles(_ urls: [URL]) {
        var failures: [String] = []
        for url in urls {
            do { _ = try FileStore.importFile(from: url) } catch {
                failures.append(error.localizedDescription)
            }
        }
        lastError = failures.isEmpty ? nil : failures.joined(separator: "\n")
        refresh()
    }

    func delete(_ entry: LibraryEntry) {
        FileStore.delete(entry)
        refresh()
    }
}
