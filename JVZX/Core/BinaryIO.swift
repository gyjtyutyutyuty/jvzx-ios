import Foundation

// MARK: - Errores

enum UnityError: LocalizedError, Equatable {
    case truncated(offset: Int, needed: Int)
    case invalidFormat(String)
    case unsupported(String)
    case compression(String)
    case schemaMismatch(String)
    case typeMismatch(String)
    case io(String)

    var errorDescription: String? {
        switch self {
        case .truncated(let offset, let needed):
            return "Archivo truncado: se necesitaban \(needed) bytes en la posición \(offset)."
        case .invalidFormat(let detail):
            return "Formato no válido: \(detail)"
        case .unsupported(let detail):
            return "No soportado: \(detail)"
        case .compression(let detail):
            return "Error de compresión: \(detail)"
        case .schemaMismatch(let detail):
            return "Esquema incompatible: \(detail)"
        case .typeMismatch(let detail):
            return "Tipo de dato incompatible: \(detail)"
        case .io(let detail):
            return "Error de entrada/salida: \(detail)"
        }
    }
}

// MARK: - Lector big/little endian sobre [UInt8]

struct ByteReader {
    let bytes: [UInt8]
    private(set) var offset: Int
    let littleEndian: Bool

    init(_ bytes: [UInt8], offset: Int = 0, littleEndian: Bool = false) {
        self.bytes = bytes
        self.offset = offset
        self.littleEndian = littleEndian
    }

    var remaining: Int { max(0, bytes.count - offset) }

    mutating func read(_ count: Int) throws -> [UInt8] {
        guard count >= 0 else { throw UnityError.invalidFormat("lectura negativa") }
        guard offset + count <= bytes.count else {
            throw UnityError.truncated(offset: offset, needed: count)
        }
        let slice = Array(bytes[offset..<(offset + count)])
        offset += count
        return slice
    }

    mutating func skip(_ count: Int) throws {
        guard offset + count <= bytes.count else {
            throw UnityError.truncated(offset: offset, needed: count)
        }
        offset += count
    }

    private mutating func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        let count = MemoryLayout<T>.size
        let raw = try read(count)
        var value: T = 0
        if littleEndian {
            var index = count - 1
            while index >= 0 {
                value = (value << 8) | T(raw[index])
                index -= 1
            }
        } else {
            for byte in raw {
                value = (value << 8) | T(byte)
            }
        }
        return value
    }

    mutating func u8() throws -> UInt8 { try integer(UInt8.self) }
    mutating func u16() throws -> UInt16 { try integer(UInt16.self) }
    mutating func u32() throws -> UInt32 { try integer(UInt32.self) }
    mutating func u64() throws -> UInt64 { try integer(UInt64.self) }
    mutating func i16() throws -> Int16 { Int16(bitPattern: try integer(UInt16.self)) }
    mutating func i32() throws -> Int32 { Int32(bitPattern: try integer(UInt32.self)) }
    mutating func i64() throws -> Int64 { Int64(bitPattern: try integer(UInt64.self)) }
    mutating func f32() throws -> Float { Float(bitPattern: try integer(UInt32.self)) }
    mutating func f64() throws -> Double { Double(bitPattern: try integer(UInt64.self)) }

    /// Cadena terminada en 0 (UTF-8, tolerante a bytes inválidos).
    mutating func cString() throws -> String {
        guard offset <= bytes.count else { throw UnityError.truncated(offset: offset, needed: 1) }
        var end = offset
        while end < bytes.count && bytes[end] != 0 { end += 1 }
        let raw = Array(bytes[offset..<end])
        offset = min(end + 1, bytes.count)
        return String(decoding: raw, as: UTF8.self)
    }

    mutating func align(_ boundary: Int = 4) {
        let remainder = offset % boundary
        if remainder != 0 { offset += boundary - remainder }
    }
}

// MARK: - Escritor

struct ByteWriter {
    private(set) var bytes: [UInt8] = []
    var littleEndian: Bool

    init(littleEndian: Bool = false) {
        self.littleEndian = littleEndian
    }

    var count: Int { bytes.count }

    mutating func append(_ data: [UInt8]) { bytes.append(contentsOf: data) }
    mutating func append(_ data: Data) { bytes.append(contentsOf: [UInt8](data)) }

    mutating func u8(_ value: UInt8) { bytes.append(value) }

    private mutating func integer<T: FixedWidthInteger>(_ value: T, _ type: T.Type) {
        let count = MemoryLayout<T>.size
        var result = [UInt8](repeating: 0, count: count)
        var v = value
        for index in 0..<count {
            let slot = littleEndian ? index : (count - 1 - index)
            result[slot] = UInt8(truncatingIfNeeded: v)
            v = v >> 8
        }
        bytes.append(contentsOf: result)
    }

    mutating func u16(_ value: UInt16) { integer(value, UInt16.self) }
    mutating func u32(_ value: UInt32) { integer(value, UInt32.self) }
    mutating func u64(_ value: UInt64) { integer(value, UInt64.self) }
    mutating func i32(_ value: Int32) { integer(UInt32(bitPattern: value), UInt32.self) }
    mutating func i64(_ value: Int64) { integer(UInt64(bitPattern: value), UInt64.self) }
    mutating func f32(_ value: Float) { integer(value.bitPattern, UInt32.self) }
    mutating func f64(_ value: Double) { integer(value.bitPattern, UInt64.self) }

    mutating func cString(_ value: String) {
        bytes.append(contentsOf: [UInt8](value.utf8))
        bytes.append(0)
    }

    mutating func align(_ boundary: Int = 4) {
        let remainder = bytes.count % boundary
        if remainder != 0 { bytes.append(contentsOf: [UInt8](repeating: 0, count: boundary - remainder)) }
    }
}

// MARK: - Utilidades

extension Array where Element == UInt8 {
    var data: Data { Data(self) }

    func hexDump(maxBytes: Int = 4096) -> String {
        let limit = Swift.min(count, maxBytes)
        var lines: [String] = []
        var index = 0
        while index < limit {
            let end = Swift.min(index + 16, limit)
            let chunk = Array(self[index..<end])
            let hex = chunk.map { String(format: "%02X", $0) }.joined(separator: " ")
            let ascii = chunk.map { byte -> String in
                (byte >= 32 && byte < 127) ? String(UnicodeScalar(byte)) : "."
            }.joined()
            lines.append(String(format: "%08X  %-47@  %@", index, hex as NSString, ascii as NSString))
            index = end
        }
        if count > maxBytes { lines.append("… (\(count - maxBytes) bytes más)") }
        return lines.joined(separator: "\n")
    }
}

func alignUp(_ value: Int, _ boundary: Int) -> Int {
    let remainder = value % boundary
    return remainder == 0 ? value : value + (boundary - remainder)
}
