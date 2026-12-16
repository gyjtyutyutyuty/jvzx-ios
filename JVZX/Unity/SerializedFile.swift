import Foundation

// MARK: - Modelos

final class SerializedObjectEntry {
    var pathID: Int64 = 0
    var byteStart: Int = 0
    var byteSize: Int = 0
    var typeID: Int = -1
    /// Posición absoluta del campo `byteStart` dentro del archivo: permite
    /// reescribirlo sin volver a serializar toda la metadata.
    var entryOffset: Int = 0
}

final class SerializedTypeRef {
    var classID: Int = 0
    var isStripped: Bool = false
    var tree: TypeTreeNode?
    var signature: String = ""
}

/// Un SerializedFile dentro del bundle (`CAB-...`).
final class SerializedFile {
    var version: Int = 21
    var metadataSize: Int = 0
    var metadataStart: Int = 16
    var dataOffset: Int = 0
    var unityVersion: String = ""
    var targetPlatform: Int = 0
    var littleEndian: Bool = false
    var types: [SerializedTypeRef] = []
    var objects: [SerializedObjectEntry] = []
    var raw: [UInt8] = []
    var metadata: [UInt8] = []
    /// Sólo para versiones >= 22.
    var reservedHeaderValue: Int64 = 0
    var endianByte: UInt8 = 1

    var objectCount: Int { objects.count }

    func body(of entry: SerializedObjectEntry) -> [UInt8] {
        let start = dataOffset + entry.byteStart
        let end = start + entry.byteSize
        guard start >= 0, end <= raw.count, start <= end else { return [] }
        return Array(raw[start..<end])
    }

    func type(for entry: SerializedObjectEntry) -> SerializedTypeRef? {
        guard entry.typeID >= 0, entry.typeID < types.count else { return nil }
        return types[entry.typeID]
    }

    // MARK: Lectura

    static func read(_ bytes: [UInt8]) throws -> SerializedFile {
        let file = SerializedFile()
        file.raw = bytes
        var reader = ByteReader(bytes, offset: 0, littleEndian: false)

        // La cabecera siempre va en big-endian. En v22+ los cuatro campos
        // clásicos siguen ahí (cero salvo la versión) y detrás vienen los
        // campos de 64 bits que realmente se usan.
        file.metadataSize = Int(try reader.u32())
        _ = try reader.u32()                       // tamaño de archivo (clásico)
        file.version = Int(try reader.u32())
        file.dataOffset = Int(try reader.u32())
        file.metadataStart = 16

        guard file.version >= 5, file.version <= 32 else {
            throw UnityError.invalidFormat("SerializedFile con versión \(file.version)")
        }

        if file.version >= 22 {
            file.metadataSize = Int(try reader.u64())
            _ = try reader.u64()                   // tamaño total de archivo
            file.dataOffset = Int(try reader.u64())
            file.reservedHeaderValue = Int64(bitPattern: try reader.u64())
            // 0 = metadata little-endian, 1 = big-endian.
            file.endianByte = file.reservedHeaderValue == 0 ? 0 : 1
            file.metadataStart = 48
        }

        file.littleEndian = file.version >= 22 ? (file.endianByte == 0) : false

        guard file.metadataSize > 0,
              file.metadataStart + file.metadataSize <= bytes.count else {
            throw UnityError.invalidFormat("SerializedFile con metadata de \(file.metadataSize) bytes")
        }
        file.metadata = Array(bytes[file.metadataStart..<(file.metadataStart + file.metadataSize)])

        var meta = ByteReader(file.metadata, offset: 0, littleEndian: file.littleEndian)
        file.unityVersion = try meta.cString()
        file.targetPlatform = Int(try meta.i32())
        let hasTypeTree = try meta.u8() != 0
        let typeCount = Int(try meta.i32())
        guard typeCount >= 0, typeCount < 100_000 else {
            throw UnityError.invalidFormat("SerializedFile con \(typeCount) tipos")
        }

        for _ in 0..<typeCount {
            let type = SerializedTypeRef()
            type.classID = Int(try meta.i32())
            if file.version >= 16 { type.isStripped = try meta.u8() != 0 }
            if file.version >= 17 {
                _ = try meta.i16()                 // scriptTypeIndex
            } else if file.version >= 15, type.classID == 114 {
                try meta.skip(16)                  // script id del MonoBehaviour
            }
            try meta.skip(16)                      // hash del tipo
            if hasTypeTree {
                type.tree = try TypeTreeReader.read(&meta)
                type.signature = TypeTreeReader.signature(of: type.tree!)
            }
            file.types.append(type)
        }

        let objectCount = Int(try meta.i32())
        guard objectCount >= 0, objectCount < 5_000_000 else {
            throw UnityError.invalidFormat("SerializedFile con \(objectCount) objetos")
        }
        for _ in 0..<objectCount {
            if file.version >= 22 { meta.align(4) }
            let entry = SerializedObjectEntry()
            entry.pathID = try meta.i64()
            entry.entryOffset = file.metadataStart + meta.offset
            if file.version >= 22 {
                entry.byteStart = Int(try meta.i64())
            } else {
                entry.byteStart = Int(try meta.u32())
            }
            entry.byteSize = Int(try meta.u32())
            entry.typeID = Int(try meta.i32())
            file.objects.append(entry)
        }

        return file
    }

    // MARK: Reconstrucción

    /// Reemplaza el cuerpo de los objetos indicados y reescribe la sección de
    /// datos. La metadata se reutiliza tal cual: sólo se parchean los campos
    /// `byteStart`/`byteSize` de la tabla de objetos, de modo que todo lo
    /// demás (tipos, referencias externas, información de usuario) queda
    /// intacto.
    func rebuild(bodies: [Int64: [UInt8]]) throws -> [UInt8] {
        guard version < 22 || metadataStart == 48 else {
            throw UnityError.unsupported("Cabecera SerializedFile v\(version) no reconocida")
        }

        var meta = metadata
        var body = [UInt8]()
        let ordered = objects.sorted { $0.pathID < $1.pathID }

        for entry in ordered {
            let data = bodies[entry.pathID] ?? bodyFor(entry)
            while body.count % 8 != 0 { body.append(0) }
            let newStart = body.count
            body.append(contentsOf: data)
            let relative = entry.entryOffset - metadataStart
            let startWidth = version >= 22 ? 8 : 4
            guard relative >= 0, relative + startWidth + 4 <= meta.count else {
                throw UnityError.invalidFormat("Entrada de objeto fuera de la metadata")
            }
            if version >= 22 {
                writeU64(&meta, at: relative, value: UInt64(newStart))
            } else {
                writeU32(&meta, at: relative, value: UInt32(newStart))
            }
            writeU32(&meta, at: relative + startWidth, value: UInt32(data.count))
        }

        let newDataOffset = alignUp(metadataStart + meta.count, 16)
        let padding = newDataOffset - (metadataStart + meta.count)
        let totalSize = newDataOffset + body.count

        var output = [UInt8]()
        output.reserveCapacity(totalSize)
        var header = ByteWriter(littleEndian: false)
        header.u32(0)                     // metadata (clásico, sin usar en v22+)
        header.u32(0)                     // tamaño (clásico)
        header.u32(UInt32(version))
        header.u32(0)                     // offset de datos (clásico)
        if version >= 22 {
            header.u64(UInt64(meta.count))
            header.u64(UInt64(totalSize))
            header.u64(UInt64(newDataOffset))
            header.u64(UInt64(bitPattern: reservedHeaderValue))
        } else {
            header.u32(UInt32(meta.count))
            header.u32(UInt32(truncatingIfNeeded: totalSize))
            header.u32(UInt32(version))
            header.u32(UInt32(newDataOffset))
        }
        output.append(contentsOf: header.bytes)
        let headerPadding = metadataStart - header.bytes.count
        if headerPadding > 0 {
            output.append(contentsOf: [UInt8](repeating: 0, count: headerPadding))
        }
        output.append(contentsOf: meta)
        output.append(contentsOf: [UInt8](repeating: 0, count: padding))
        output.append(contentsOf: body)
        return output
    }

    private func bodyFor(_ entry: SerializedObjectEntry) -> [UInt8] {
        body(of: entry)
    }

    private func writeU32(_ buffer: inout [UInt8], at index: Int, value: UInt32) {
        guard index + 4 <= buffer.count else { return }
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)
        ]
        let ordered: [UInt8] = littleEndian ? Array(bytes.reversed()) : bytes
        for (offset, byte) in ordered.enumerated() {
            buffer[index + offset] = byte
        }
    }

    private func writeU64(_ buffer: inout [UInt8], at index: Int, value: UInt64) {
        guard index + 8 <= buffer.count else { return }
        let bytes: [UInt8] = [
            UInt8((value >> 56) & 0xFF), UInt8((value >> 48) & 0xFF),
            UInt8((value >> 40) & 0xFF), UInt8((value >> 32) & 0xFF),
            UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)
        ]
        let ordered: [UInt8] = littleEndian ? Array(bytes.reversed()) : bytes
        for (offset, byte) in ordered.enumerated() {
            buffer[index + offset] = byte
        }
    }
}
