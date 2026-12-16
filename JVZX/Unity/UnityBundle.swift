import Foundation

// MARK: - Modelos del contenedor

final class BundleBlock {
    var uncompressedSize: Int = 0
    var compressedSize: Int = 0
    var flags: Int = 0
    var data: [UInt8] = []

    var compression: CompressionType {
        CompressionType(rawValue: flags & 0x3F) ?? .none
    }
}

final class BundleNode {
    var path: String = ""
    var offset: Int = 0
    var size: Int = 0
    var flags: Int = 0
    var data: [UInt8] = []
}

enum BundleHeaderVariant {
    case unityFS
    case legacy
    /// Archivo suelto que es directamente un SerializedFile (.assets,
    /// globalgamemanagers, level0...). No hay contenedor que reconstruir.
    case serializedFile
}

final class UnityBundle {
    var signature: String = ""
    var version: Int = 0
    var unityVersion: String = ""
    var unityRevision: String = ""
    var fileSize: Int = 0
    var blocksInfoSize: Int = 0
    var blocksInfoUncompressed: Int = 0
    var flags: Int = 0
    var blocks: [BundleBlock] = []
    var nodes: [BundleNode] = []
    var variant: BundleHeaderVariant = .unityFS

    var compression: CompressionType {
        CompressionType(rawValue: flags & 0x3F) ?? .none
    }

    var isLegacy: Bool { variant == .legacy }
    var isBareSerializedFile: Bool { variant == .serializedFile }

    static let blockChunkSize = 0x20000

    // MARK: Lectura

    static func read(_ bytes: [UInt8], progress: ((Double) -> Void)? = nil) throws -> UnityBundle {
        guard bytes.count >= 16 else {
            throw UnityError.invalidFormat("El archivo es demasiado pequeño para ser un AssetBundle")
        }
        var reader = ByteReader(bytes)
        let signature = try reader.cString()
        if ["UnityFS", "UnityRaw", "UnityWeb", "UnityArchive"].contains(signature) {
            if signature == "UnityFS" {
                return try readUnityFS(bytes: bytes, signature: signature, reader: &reader, progress: progress)
            }
            return try readLegacy(bytes: bytes, signature: signature, reader: &reader)
        }
        // Sin firma de contenedor: puede ser un SerializedFile suelto, que es
        // como Unity distribuye .assets, globalgamemanagers o level0.
        if let probe = try? SerializedFile.read(bytes), !probe.unityVersion.isEmpty {
            let bundle = UnityBundle()
            bundle.signature = "SerializedFile"
            bundle.variant = .serializedFile
            bundle.unityVersion = probe.unityVersion
            bundle.unityRevision = probe.unityVersion
            bundle.version = probe.version
            bundle.fileSize = bytes.count
            let node = BundleNode()
            node.path = "mainData"
            node.offset = 0
            node.size = bytes.count
            node.data = bytes
            bundle.nodes = [node]
            return bundle
        }
        throw UnityError.invalidFormat("Firma '\(signature)' desconocida (se esperaba UnityFS/UnityRaw/UnityWeb o un SerializedFile)")
    }

    private static func readUnityFS(bytes: [UInt8], signature: String,
                                    reader: inout ByteReader,
                                    progress: ((Double) -> Void)?) throws -> UnityBundle {
        let bundle = UnityBundle()
        bundle.signature = signature
        bundle.variant = .unityFS
        bundle.version = Int(try reader.u32())
        bundle.unityVersion = try reader.cString()
        bundle.unityRevision = try reader.cString()
        bundle.fileSize = Int(try reader.i64())
        bundle.blocksInfoSize = Int(try reader.u32())
        bundle.blocksInfoUncompressed = Int(try reader.u32())
        bundle.flags = Int(try reader.u32())

        guard bundle.version >= 2, bundle.version <= 16 else {
            throw UnityError.invalidFormat("Versión de bundle \(bundle.version) no soportada")
        }
        guard bundle.blocksInfoSize > 0, bundle.blocksInfoUncompressed > 0 else {
            throw UnityError.invalidFormat("Bloque de directorio con tamaños inválidos")
        }

        let infoAtEnd = (bundle.flags & 0x80) != 0
        let infoStart = infoAtEnd ? (bytes.count - bundle.blocksInfoSize) : reader.offset
        guard infoStart >= 0, infoStart + bundle.blocksInfoSize <= bytes.count else {
            throw UnityError.invalidFormat("El directorio del bundle apunta fuera del archivo")
        }
        let payload = Array(bytes[infoStart..<(infoStart + bundle.blocksInfoSize)])

        let infoBytes = try decompress(payload, compression: bundle.compression,
                                       expectedSize: bundle.blocksInfoUncompressed,
                                       label: "directorio")

        var info = ByteReader(infoBytes)
        if bundle.version >= 7 {
            try info.skip(16)   // hash de los bloques
        }
        let blockCount = Int(try info.i32())
        guard blockCount >= 0, blockCount <= 1_000_000 else {
            throw UnityError.invalidFormat("Directorio con \(blockCount) bloques")
        }
        for _ in 0..<blockCount {
            let block = BundleBlock()
            block.uncompressedSize = Int(try info.u32())
            block.compressedSize = Int(try info.u32())
            block.flags = bundle.version >= 7 ? Int(try info.u16()) : bundle.flags
            bundle.blocks.append(block)
        }
        let nodeCount = Int(try info.i32())
        guard nodeCount >= 0, nodeCount <= 1_000_000 else {
            throw UnityError.invalidFormat("Directorio con \(nodeCount) nodos")
        }
        for _ in 0..<nodeCount {
            let node = BundleNode()
            node.path = try info.cString()
            if bundle.version >= 7 {
                node.offset = Int(try info.i64())
                node.size = Int(try info.i64())
            } else {
                node.offset = Int(try info.u32())
                node.size = Int(try info.u32())
            }
            node.flags = Int(try info.u32())
            bundle.nodes.append(node)
        }

        // Datos de los bloques, en orden.
        var cursor = infoStart + bundle.blocksInfoSize
        var blob = [UInt8]()
        let totalUncompressed = bundle.blocks.reduce(0) { $0 + $1.uncompressedSize }
        blob.reserveCapacity(totalUncompressed)

        for (index, block) in bundle.blocks.enumerated() {
            guard cursor + block.compressedSize <= bytes.count else {
                throw UnityError.truncated(offset: cursor, needed: block.compressedSize)
            }
            let raw = Array(bytes[cursor..<(cursor + block.compressedSize)])
            cursor += block.compressedSize
            block.data = raw
            blob.append(contentsOf: try decompress(raw, compression: block.compression,
                                                    expectedSize: block.uncompressedSize,
                                                    label: "bloque \(index)"))
            progress?(Double(index + 1) / Double(max(bundle.blocks.count, 1)))
        }

        for node in bundle.nodes {
            guard node.offset >= 0, node.size >= 0, node.offset + node.size <= blob.count else {
                throw UnityError.invalidFormat("El nodo '\(node.path)' apunta fuera de los datos")
            }
            node.data = Array(blob[node.offset..<(node.offset + node.size)])
        }
        return bundle
    }

    private static func readLegacy(bytes: [UInt8], signature: String,
                                   reader: inout ByteReader) throws -> UnityBundle {
        let bundle = UnityBundle()
        bundle.signature = signature
        bundle.variant = .legacy
        bundle.version = Int(try reader.u32())
        bundle.unityVersion = try reader.cString()
        bundle.unityRevision = try reader.cString()

        // UnityRaw/UnityWeb incrustan el SerializedFile tras una cabecera de
        // tamaño variable según la versión. Se localiza validando la cabecera
        // del SerializedFile (tamaños coherentes con el resto del archivo).
        let searchLimit = min(bytes.count - 16, reader.offset + 512)
        var payloadStart: Int?
        var candidate = reader.offset
        while candidate <= searchLimit {
            if let found = validateSerializedHeader(bytes, at: candidate) {
                payloadStart = candidate
                _ = found
                break
            }
            candidate += 4
        }
        guard let start = payloadStart else {
            throw UnityError.invalidFormat(
                "Contenedor \(signature) sin un SerializedFile reconocible dentro")
        }
        let node = BundleNode()
        node.path = "mainData"
        node.offset = 0
        node.size = bytes.count - start
        node.data = Array(bytes[start...])
        bundle.nodes = [node]
        return bundle
    }

    private static func validateSerializedHeader(_ bytes: [UInt8], at offset: Int) -> Bool? {
        guard offset + 16 <= bytes.count else { return nil }
        var probe = ByteReader(bytes, offset: offset)
        guard let metadataSize = try? probe.u32(),
              let fileSize = try? probe.u32(),
              let version = try? probe.u32(),
              let dataOffset = try? probe.u32() else { return nil }
        let meta = Int(metadataSize)
        let size = Int(fileSize)
        let data = Int(dataOffset)
        guard version >= 5, version <= 32, meta > 0, data > 0 else { return nil }
        guard 16 + meta <= bytes.count - offset else { return nil }
        guard size <= bytes.count - offset + 64, size >= data else { return nil }
        return true
    }

    static func decompress(_ payload: [UInt8], compression: CompressionType,
                           expectedSize: Int, label: String) throws -> [UInt8] {
        switch compression {
        case .none:
            guard payload.count == expectedSize else {
                throw UnityError.compression("\(label): \(payload.count) bytes sin comprimir != \(expectedSize) esperados")
            }
            return payload
        case .lz4, .lz4hc:
            return try LZ4.decompress(payload, expectedSize: expectedSize)
        case .lzma:
            return try LZMADecoder.decompress(payload, expectedSize: expectedSize)
        }
    }

    // MARK: Escritura

    /// Reconstruye el contenedor UnityFS con la compresión indicada.
    /// Los datos de los nodos se concatenan y se reparten en bloques de
    /// 128 KiB, igual que hace Unity al empaquetar.
    static func serialize(_ bundle: UnityBundle, compression: CompressionType,
                          preserveOriginal: Bool = false,
                          progress: ((Double) -> Void)? = nil) throws -> [UInt8] {
        var blob = [UInt8]()
        var nodeOffsets: [(Int, Int)] = []
        for node in bundle.nodes {
            nodeOffsets.append((blob.count, node.data.count))
            blob.append(contentsOf: node.data)
        }

        var blocks: [BundleBlock] = []
        var cursor = 0
        if blob.isEmpty { blob = [] }
        repeat {
            let end = min(cursor + blockChunkSize, blob.count)
            let chunk = Array(blob[cursor..<end])
            let block = BundleBlock()
            block.uncompressedSize = chunk.count
            var blockCompression = compression
            if preserveOriginal, cursor / blockChunkSize < bundle.blocks.count {
                blockCompression = bundle.blocks[cursor / blockChunkSize].compression
            }
            switch blockCompression {
            case .none:
                block.data = chunk
            case .lz4, .lz4hc:
                block.data = LZ4.compress(chunk, highCompression: blockCompression == .lz4hc)
            case .lzma:
                block.data = LZMAEncoder.compress(chunk)
            }
            block.compressedSize = block.data.count
            block.flags = blockCompression.rawValue
            blocks.append(block)
            cursor = end
            progress?(0.5 * Double(cursor) / Double(max(blob.count, 1)))
        } while cursor < blob.count

        if blocks.isEmpty {
            let block = BundleBlock()
            block.uncompressedSize = 0
            block.compressedSize = 0
            block.flags = compression.rawValue
            blocks.append(block)
        }

        // Directorio
        var directory = ByteWriter(littleEndian: false)
        if bundle.version >= 7 {
            directory.append([UInt8](repeating: 0, count: 16))
        }
        directory.i32(Int32(blocks.count))
        for block in blocks {
            directory.u32(UInt32(block.uncompressedSize))
            directory.u32(UInt32(block.compressedSize))
            if bundle.version >= 7 { directory.u16(UInt16(block.flags)) }
        }
        directory.i32(Int32(bundle.nodes.count))
        for (index, node) in bundle.nodes.enumerated() {
            let offset = nodeOffsets[index].0
            directory.cString(node.path)
            if bundle.version >= 7 {
                directory.i64(Int64(offset))
                directory.i64(Int64(node.data.count))
            } else {
                directory.u32(UInt32(offset))
                directory.u32(UInt32(node.data.count))
            }
            directory.u32(UInt32(node.flags))
        }

        let plainDirectory = directory.bytes
        let packedDirectory: [UInt8]
        switch compression {
        case .none: packedDirectory = plainDirectory
        case .lz4, .lz4hc:
            packedDirectory = LZ4.compress(plainDirectory, highCompression: compression == .lz4hc)
        case .lzma:
            packedDirectory = LZMAEncoder.compress(plainDirectory)
        }

        var body = packedDirectory
        for block in blocks { body.append(contentsOf: block.data) }

        let version = bundle.version >= 7 ? bundle.version : 7
        var header = ByteWriter(littleEndian: false)
        header.cString("UnityFS")
        header.u32(UInt32(version))
        header.cString(bundle.unityVersion.isEmpty ? "2021.3.15f1" : bundle.unityVersion)
        header.cString(bundle.unityRevision.isEmpty ? "2021.3.15f1" : bundle.unityRevision)
        let totalSize = header.count + 8 + 8 + 4 + body.count
        header.i64(Int64(totalSize))
        header.u32(UInt32(packedDirectory.count))
        header.u32(UInt32(plainDirectory.count))
        header.u32(preserveOriginal ? UInt32(bundle.flags)
                                    : UInt32((bundle.flags & 0xFFFF_FFC0) | compression.rawValue))

        progress?(0.95)
        var output = header.bytes
        output.append(contentsOf: body)
        return output
    }
}
