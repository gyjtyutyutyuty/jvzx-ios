import Foundation
#if canImport(Combine)
import Combine
#endif

// MARK: - Objeto visible en el explorador

struct AssetObject: Identifiable, Hashable {
    let id: String
    let containerIndex: Int
    let containerPath: String
    let pathID: Int64
    let classID: Int
    let typeName: String
    let name: String
    let byteSize: Int
    let hasTypeTree: Bool
    let typeSignature: String

    var displayName: String {
        if !name.isEmpty { return name }
        return "\(typeName) \(pathID)"
    }

    var typeLabel: String { typeName }

    var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteSize), countStyle: .file)
    }
}

struct ContainerInfo: Identifiable {
    let id: Int
    let path: String
    let objectCount: Int
    let unityVersion: String
    let fileVersion: Int
}

// MARK: - Documento

final class AssetDocument: ObservableObject {

    let url: URL
    let bundle: UnityBundle
    let files: [SerializedFile]
    /// Índice de nodo -> índice dentro de `files` (-1 si el nodo no es un SerializedFile).
    let nodeFileIndex: [Int]
    let containers: [ContainerInfo]
    let objects: [AssetObject]
    let skippedNodes: [String]

    @Published private(set) var edits: [String: [UInt8]] = [:]

    init(url: URL, bundle: UnityBundle, files: [SerializedFile], nodeFileIndex: [Int],
         containers: [ContainerInfo], objects: [AssetObject], skipped: [String]) {
        self.url = url
        self.bundle = bundle
        self.files = files
        self.nodeFileIndex = nodeFileIndex
        self.containers = containers
        self.objects = objects
        self.skippedNodes = skipped
    }

    var name: String { url.lastPathComponent }

    var totalObjectBytes: Int {
        objects.reduce(0) { $0 + $1.byteSize }
    }

    var modifiedCount: Int { edits.count }

    func object(with id: String) -> AssetObject? {
        objects.first { $0.id == id }
    }

    func file(for object: AssetObject) -> SerializedFile? {
        guard object.containerIndex >= 0, object.containerIndex < files.count else { return nil }
        return files[object.containerIndex]
    }

    func file(forNode index: Int) -> SerializedFile? {
        guard index >= 0, index < nodeFileIndex.count else { return nil }
        let mapped = nodeFileIndex[index]
        guard mapped >= 0, mapped < files.count else { return nil }
        return files[mapped]
    }

    func containerIndex(forNode index: Int) -> Int {
        guard index >= 0, index < nodeFileIndex.count else { return -1 }
        return nodeFileIndex[index]
    }

    func entry(for object: AssetObject) -> SerializedObjectEntry? {
        file(for: object)?.objects.first { $0.pathID == object.pathID }
    }

    func originalBody(for object: AssetObject) -> [UInt8]? {
        guard let file = file(for: object), let entry = entry(for: object) else { return nil }
        return file.body(of: entry)
    }

    func currentBody(for object: AssetObject) -> [UInt8]? {
        edits[object.id] ?? originalBody(for: object)
    }

    func setBody(_ body: [UInt8], for object: AssetObject) {
        if let original = originalBody(for: object), original == body {
            edits.removeValue(forKey: object.id)
        } else {
            edits[object.id] = body
        }
    }

    func restore(_ object: AssetObject) {
        edits.removeValue(forKey: object.id)
    }

    func restoreAll() {
        edits.removeAll()
    }

    var typeList: [(key: String, count: Int)] {
        var counts: [String: Int] = [:]
        for object in objects { counts[object.typeName, default: 0] += 1 }
        return counts.map { (key: $0.key, count: $0.value) }
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
    }

    // MARK: Carga

    struct LoadProgress {
        var stage: String
        var fraction: Double
    }

    static func load(url: URL, progress: @escaping (LoadProgress) -> Void) throws -> AssetDocument {
        progress(LoadProgress(stage: "Leyendo archivo", fraction: 0.02))
        let data = try Data(contentsOf: url)
        let bytes = [UInt8](data)

        progress(LoadProgress(stage: "Analizando contenedor", fraction: 0.05))
        let bundle = try UnityBundle.read(bytes) { value in
            progress(LoadProgress(stage: "Descomprimiendo bloques", fraction: 0.05 + value * 0.35))
        }

        var files: [SerializedFile] = []
        var objects: [AssetObject] = []
        var containers: [ContainerInfo] = []
        var skipped: [String] = []
        var nodeFileIndex: [Int] = []

        for (nodeIndex, node) in bundle.nodes.enumerated() {
            let base = 0.4 + 0.5 * Double(nodeIndex) / Double(max(bundle.nodes.count, 1))
            progress(LoadProgress(stage: "Leyendo \(node.path)", fraction: base))
            do {
                let file = try SerializedFile.read(node.data)
                let containerIndex = files.count
                nodeFileIndex.append(containerIndex)
                files.append(file)
                containers.append(ContainerInfo(id: containerIndex,
                                                path: node.path,
                                                objectCount: file.objects.count,
                                                unityVersion: file.unityVersion,
                                                fileVersion: file.version))
                for entry in file.objects {
                    let typeRef = file.type(for: entry)
                    let classID = typeRef?.classID ?? -1
                    let tree = typeRef?.tree
                    let body = file.body(of: entry)
                    var name = ""
                    if let tree {
                        name = TypeTreeCoding.objectName(tree: tree, data: body,
                                                         littleEndian: file.littleEndian) ?? ""
                    }
                    let object = AssetObject(
                        id: "\(node.path)#\(entry.pathID)",
                        containerIndex: containerIndex,
                        containerPath: node.path,
                        pathID: entry.pathID,
                        classID: classID,
                        typeName: tree?.name ?? UnityClass.name(for: classID),
                        name: name,
                        byteSize: entry.byteSize,
                        hasTypeTree: tree != nil,
                        typeSignature: typeRef?.signature ?? ""
                    )
                    objects.append(object)
                }
            } catch {
                skipped.append("\(node.path): \(error.localizedDescription)")
                nodeFileIndex.append(-1)
            }
        }

        progress(LoadProgress(stage: "Preparando explorador", fraction: 0.95))
        objects.sort { lhs, rhs in
            if lhs.containerIndex != rhs.containerIndex { return lhs.containerIndex < rhs.containerIndex }
            return lhs.pathID < rhs.pathID
        }
        progress(LoadProgress(stage: "Listo", fraction: 1.0))

        return AssetDocument(url: url, bundle: bundle, files: files, nodeFileIndex: nodeFileIndex,
                             containers: containers, objects: objects, skipped: skipped)
    }
}
