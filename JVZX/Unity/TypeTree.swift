import Foundation

// MARK: - Compresión

enum CompressionType: Int, CaseIterable, Identifiable {
    case none = 0
    case lzma = 1
    case lz4 = 2
    case lz4hc = 3

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .none: return "Sin compresión"
        case .lzma: return "LZMA"
        case .lz4: return "LZ4"
        case .lz4hc: return "LZ4HC"
        }
    }

    var shortName: String {
        switch self {
        case .none: return "none"
        case .lzma: return "lzma"
        case .lz4: return "lz4"
        case .lz4hc: return "lz4hc"
        }
    }
}

// MARK: - Tipos de Unity

enum UnityClass {
    /// Mapa parcial de ClassID -> nombre de clase. Se usa para objetos sin
    /// TypeTree y para los filtros de la interfaz.
    static let names: [Int: String] = [
        1: "GameObject", 2: "Component", 4: "Transform", 8: "Behaviour",
        20: "Camera", 21: "Material", 23: "MeshRenderer", 25: "Renderer",
        27: "Texture", 28: "Texture2D", 33: "MeshFilter", 43: "Mesh",
        48: "Shader", 49: "TextAsset", 54: "Rigidbody", 56: "Collider",
        65: "BoxCollider", 74: "AnimationClip", 82: "AudioClip",
        83: "AudioListener", 90: "Avatar", 91: "AnimatorController",
        95: "Animator", 96: "TrailRenderer", 104: "RenderSettings",
        108: "Light", 111: "Animation", 114: "MonoBehaviour", 115: "MonoScript",
        120: "LineRenderer", 128: "Font", 135: "SphereCollider",
        136: "CapsuleCollider", 137: "SkinnedMeshRenderer", 142: "AssetBundle",
        143: "AssetBundleManifest", 144: "Avatar", 145: "SpriteRenderer",
        150: "PreloadData", 152: "MovieTexture", 153: "ConfigurableJoint",
        154: "TerrainCollider", 156: "TerrainData", 157: "LightmapSettings",
        181: "Sprite", 189: "Material", 199: "ParticleSystem",
        205: "LODGroup", 206: "RenderTexture", 210: "SortingGroup",
        212: "SpriteAtlas", 213: "SpriteAtlas", 222: "CanvasRenderer",
        223: "Canvas", 224: "RectTransform", 225: "CanvasGroup",
        226: "BillboardAsset", 227: "BillboardRenderer", 228: "SpeedTreeWindAsset",
        231: "Prefab", 240: "AudioMixer", 241: "AudioMixerController",
        244: "AudioMixerGroupController", 245: "AudioMixerSnapshotController",
        246: "AudioMixerEffectController", 258: "LightProbeGroup",
        271: "AnimatorOverrideController", 272: "AnimatorOverrideController",
        290: "AssetBundle", 329: "VideoClip", 331: "VideoPlayer",
        850595691: "LightingSettings", 1001: "PrefabInstance",
        1002: "EditorExtension", 1003: "AssetBundle", 1004: "PrefabInstance",
        1005: "Mesh", 1011: "Material", 1012: "Texture", 1013: "Texture2D",
        1020: "Cubemap", 1026: "RenderTexture", 1120: "AnimationClip",
        1126: "AnimatorController", 1155: "MonoScript", 1213: "AudioClip",
        1420: "AssetBundle", 1430: "AssetBundle"
    ]

    static func name(for classID: Int) -> String {
        names[classID] ?? "ClassID \(classID)"
    }
}

// MARK: - TypeTree

final class TypeTreeNode {
    let type: String
    let name: String
    let level: Int
    let byteSize: Int
    let metaFlag: Int
    let typeFlags: UInt8
    var children: [TypeTreeNode] = []

    init(type: String, name: String, level: Int, byteSize: Int, metaFlag: Int, typeFlags: UInt8) {
        self.type = type
        self.name = name
        self.level = level
        self.byteSize = byteSize
        self.metaFlag = metaFlag
        self.typeFlags = typeFlags
    }

    /// 0x4000 = el campo se alinea a 4 bytes tras leerse.
    var requiresAlignment: Bool { (metaFlag & 0x4000) != 0 }

    var isArray: Bool { type == "Array" }

    /// Nodo "size" de un Array.
    var arraySizeChild: TypeTreeNode? {
        children.first(where: { $0.name == "size" }) ?? children.first
    }

    /// Nodo "data" de un Array (la especificación del elemento).
    var arrayDataElement: TypeTreeNode? {
        guard let dataChild = children.first(where: { $0.name == "data" }) ?? children.last else { return nil }
        return dataChild.children.first ?? dataChild
    }

    var isPrimitive: Bool { UnityPrimitive.spec(for: type) != nil }

    func dumpDescription(indent: Int = 0) -> String {
        let pad = String(repeating: "  ", count: indent)
        var text = "\(pad)\(name) : \(type)\(byteSize > 0 ? " [\(byteSize)]" : "")\n"
        for child in children { text += child.dumpDescription(indent: indent + 1) }
        return text
    }
}

enum TypeTreeReader {

    static func read(_ reader: inout ByteReader) throws -> TypeTreeNode {
        let nodeCount = Int(try reader.i32())
        let stringBufferSize = Int(try reader.i32())
        guard nodeCount >= 0, nodeCount < 1_000_000 else {
            throw UnityError.invalidFormat("TypeTree con \(nodeCount) nodos")
        }
        guard stringBufferSize >= 0, stringBufferSize < 64 * 1024 * 1024 else {
            throw UnityError.invalidFormat("TypeTree con buffer de cadenas de \(stringBufferSize) bytes")
        }

        struct RawNode {
            let level: Int
            let typeFlags: UInt8
            let typeOffset: UInt32
            let nameOffset: UInt32
            let byteSize: Int
            let metaFlag: Int
        }

        var raws: [RawNode] = []
        raws.reserveCapacity(nodeCount)
        for _ in 0..<nodeCount {
            let nodeVersion = Int(try reader.u16())
            let level = Int(try reader.u8())
            let typeFlags = try reader.u8()
            let typeOffset = try reader.u32()
            let nameOffset = try reader.u32()
            let byteSize = Int(try reader.i32())
            _ = try reader.i32()          // índice
            let metaFlag = Int(try reader.i32())
            if nodeVersion >= 19 {
                _ = try reader.u64()      // hash del tipo referenciado
            }
            raws.append(RawNode(level: level, typeFlags: typeFlags, typeOffset: typeOffset,
                                nameOffset: nameOffset, byteSize: byteSize, metaFlag: metaFlag))
        }

        let stringBuffer = try reader.read(stringBufferSize)
        reader.align(4)

        func string(at offset: UInt32) -> String {
            let start = Int(offset & 0x7FFF_FFFF)
            guard start >= 0, start < stringBuffer.count else { return "" }
            var end = start
            while end < stringBuffer.count && stringBuffer[end] != 0 { end += 1 }
            return String(decoding: stringBuffer[start..<end], as: UTF8.self)
        }

        var stack: [TypeTreeNode] = []
        var root: TypeTreeNode?

        for raw in raws {
            let node = TypeTreeNode(type: string(at: raw.typeOffset),
                                    name: string(at: raw.nameOffset),
                                    level: raw.level,
                                    byteSize: raw.byteSize,
                                    metaFlag: raw.metaFlag,
                                    typeFlags: raw.typeFlags)
            while let last = stack.last, last.level >= raw.level {
                stack.removeLast()
            }
            if let parent = stack.last {
                parent.children.append(node)
            } else if root == nil {
                root = node
            } else {
                break // árbol mal formado: se conserva lo leído
            }
            stack.append(node)
        }

        guard let tree = root else {
            throw UnityError.invalidFormat("TypeTree vacío")
        }
        return tree
    }

    /// Firma estable del árbol, usada para validar que un dump importado
    /// corresponde exactamente al mismo esquema.
    static func signature(of root: TypeTreeNode) -> String {
        var text = ""
        func walk(_ node: TypeTreeNode, _ level: Int) {
            text += "\(level)|\(node.type)|\(node.name)|\(node.byteSize)|\(node.metaFlag)\n"
            for child in node.children { walk(child, level + 1) }
        }
        walk(root, 0)
        return SHA256.hexDigest([UInt8](text.utf8))
    }
}

// MARK: - Primitivos

struct UnityPrimitive {
    let format: String
    let size: Int
    let isFloat: Bool
    let isSigned: Bool

    init(_ format: String, _ size: Int, float: Bool = false, signed: Bool = true) {
        self.format = format
        self.size = size
        self.isFloat = float
        self.isSigned = signed
    }

    static let table: [String: UnityPrimitive] = [
        "SInt8": UnityPrimitive("i8", 1),
        "UInt8": UnityPrimitive("u8", 1, signed: false),
        "char": UnityPrimitive("u8", 1, signed: false),
        "bool": UnityPrimitive("bool", 1, signed: false),
        "SInt16": UnityPrimitive("i16", 2),
        "short": UnityPrimitive("i16", 2),
        "UInt16": UnityPrimitive("u16", 2, signed: false),
        "unsigned short": UnityPrimitive("u16", 2, signed: false),
        "SInt32": UnityPrimitive("i32", 4),
        "int": UnityPrimitive("i32", 4),
        "UInt32": UnityPrimitive("u32", 4, signed: false),
        "unsigned int": UnityPrimitive("u32", 4, signed: false),
        "SInt64": UnityPrimitive("i64", 8),
        "long long": UnityPrimitive("i64", 8),
        "UInt64": UnityPrimitive("u64", 8, signed: false),
        "unsigned long long": UnityPrimitive("u64", 8, signed: false),
        "float": UnityPrimitive("f32", 4, float: true),
        "double": UnityPrimitive("f64", 8, float: true)
    ]

    static func spec(for type: String) -> UnityPrimitive? { table[type] }
}
