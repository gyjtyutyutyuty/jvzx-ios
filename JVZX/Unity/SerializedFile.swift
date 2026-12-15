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

        file.metadataSize = Int(try reader.u32())
        _ = try reader.u32()                       // tamaño de archivo (clásico)
        file.version = Int(try reader.u32())
        file.dataOffset = Int(try reader.u32())
        file.metadataStart = 16

        if file.version >= 22 {
            let metadataSize = Int(try reader.u32())
            let fileSize = try reader.i64()
            let dataOffset = Int(try reader.i64())
            file.reservedHeaderValue = try reader.i64()
            file.endianByte = try reader.u8()
            try reader.skip(3)
            file.metadataSize = metadataSize
            file.dataOffset = dataOffset
            file.metadataStart = 48
            _ = fileSize
        }

        file.littleEndian = file.version >= 22 ? (file.endianByte == 0) : false

        guard file.metadataSize > 0, file.metadataStart + file.metadataSize <= bytes.count else {
            throw UnityError.invalidFormat("SerializedFile con metadata de \(file.metadataSize) bytes")
        }
        file.metadata = Array(bytes[file.metadataStart..<(file.metadataStart + file.metadataSize)])

        var meta = ByteReader(file.metadata, offset: 0, littleEndian: file.littleEndian)
        file.unityVersion = try meta.cString()
        meta.align(4)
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
            if file.version < 17 { try meta.skip(2) }
            if type.classID == 114 { try meta.skip(16) }   // MonoBehaviour: script id
            try meta.skip(16)                                // hash del tipo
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
            entry.byteStart = Int(try meta.u32())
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
            guard relative >= 0, relative + 8 <= meta.count else {
                throw UnityError.invalidFormat("Entrada de objeto fuera de la metadata")
            }
            writeU32(&meta, at: relative, value: UInt32(newStart))
            writeU32(&meta, at: relative + 4, value: UInt32(data.count))
        }

        let newDataOffset = alignUp(metadataStart + meta.count, 16)
        let padding = newDataOffset - (metadataStart + meta.count)
        let totalSize = newDataOffset + body.count

        var output = [UInt8]()
        output.reserveCapacity(totalSize)
        var header = ByteWriter(littleEndian: false)
        header.u32(UInt32(meta.count))
        header.u32(UInt32(truncatingIfNeeded: totalSize))
        header.u32(UInt32(version))
        header.u32(UInt32(newDataOffset))
        if version >= 22 {
            header.u32(UInt32(meta.count))
            header.i64(Int64(totalSize))
            header.i64(Int64(newDataOffset))
            header.i64(reservedHeaderValue)
            header.u8(endianByte)
            header.u8(0)
            header.u8(0)
            header.u8(0)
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
}
