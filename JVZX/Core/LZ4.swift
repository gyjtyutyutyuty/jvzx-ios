import Foundation

/// Códec de bloques LZ4 (bloques crudos, sin cabecera de frame), que es el
/// formato que usa Unity dentro de cada bloque de un archivo UnityFS.
/// La variante LZ4HC comparte formato de descompresión; solo cambia el
/// esfuerzo del codificador (búsqueda en cadena de coincidencias).
enum LZ4 {

    private static let minMatch = 4
    private static let matchFinderLimit = 12   // últimos 12 bytes: sin coincidencias
    private static let lastLiterals = 5

    // MARK: Descompresión

    static func decompress(_ source: [UInt8], expectedSize: Int? = nil) throws -> [UInt8] {
        var output = [UInt8]()
        output.reserveCapacity(expectedSize ?? (source.count * 3))
        var index = 0
        let count = source.count

        while index < count {
            let token = source[index]
            index += 1

            // Longitud de literales
            var literalLength = Int(token >> 4)
            if literalLength == 15 {
                while true {
                    guard index < count else { throw UnityError.compression("LZ4: longitud de literales truncada") }
                    let byte = Int(source[index])
                    index += 1
                    literalLength += byte
                    if byte != 255 { break }
                }
            }
            guard index + literalLength <= count else {
                throw UnityError.compression("LZ4: literales fuera de rango")
            }
            if literalLength > 0 {
                output.append(contentsOf: source[index..<(index + literalLength)])
                index += literalLength
            }

            if index >= count { break } // última secuencia

            guard index + 2 <= count else { throw UnityError.compression("LZ4: desplazamiento truncado") }
            let distance = Int(source[index]) | (Int(source[index + 1]) << 8)
            index += 2
            guard distance > 0, distance <= output.count else {
                throw UnityError.compression("LZ4: distancia de coincidencia inválida (\(distance))")
            }

            var matchLength = Int(token & 0x0F)
            if matchLength == 15 {
                while true {
                    guard index < count else { throw UnityError.compression("LZ4: longitud de coincidencia truncada") }
                    let byte = Int(source[index])
                    index += 1
                    matchLength += byte
                    if byte != 255 { break }
                }
            }
            matchLength += minMatch

            var sourceIndex = output.count - distance
            for _ in 0..<matchLength {
                output.append(output[sourceIndex])
                sourceIndex += 1
            }
        }

        if let expected = expectedSize, output.count != expected {
            throw UnityError.compression("LZ4: tamaño final \(output.count) != esperado \(expected)")
        }
        return output
    }

    // MARK: Compresión

    static func compress(_ source: [UInt8], highCompression: Bool = false) -> [UInt8] {
        let count = source.count
        if count == 0 { return [0] }

        var output = [UInt8]()
        output.reserveCapacity(count + count / 255 + 16)
        var table = [UInt32: Int]()
        table.reserveCapacity(4096)
        var chains = [UInt32: [Int]]()

        var anchor = 0
        var index = 0
        let limit = count - matchFinderLimit

        func key(at position: Int) -> UInt32 {
            (UInt32(source[position]) << 24) | (UInt32(source[position + 1]) << 16)
                | (UInt32(source[position + 2]) << 8) | UInt32(source[position + 3])
        }

        while index <= limit, index + 4 <= count {
            let k = key(at: index)
            var candidate: Int?

            if highCompression {
                var history = chains[k] ?? []
                var best: Int?
                var bestLength = 0
                let maxLength = min(count - index, count - lastLiterals - index)
                for candidateIndex in history.suffix(32).reversed() {
                    var length = 0
                    while length < maxLength, source[candidateIndex + length] == source[index + length] {
                        length += 1
                    }
                    if length > bestLength {
                        bestLength = length
                        best = candidateIndex
                    }
                }
                if bestLength >= minMatch { candidate = best }
                history.append(index)
                if history.count > 64 { history.removeFirst() }
                chains[k] = history
            } else {
                candidate = table[k]
                table[k] = index
            }

            guard let match = candidate, index - match <= 65_535 else {
                index += 1
                continue
            }

            var matchLength = 4
            let maximum = count - lastLiterals - index
            while matchLength < maximum, source[match + matchLength] == source[index + matchLength] {
                matchLength += 1
            }

            let literalStart = anchor
            let literalCount = index - literalStart
            let tokenIndex = output.count
            output.append(0)

            var token: UInt8 = 0
            if literalCount >= 15 {
                token |= 0xF0
                var remainder = literalCount - 15
                while remainder >= 255 {
                    output.append(255)
                    remainder -= 255
                }
                output.append(UInt8(remainder))
            } else {
                token |= UInt8(literalCount) << 4
            }
            if literalCount > 0 {
                output.append(contentsOf: source[literalStart..<index])
            }

            let distance = index - match
            output.append(UInt8(distance & 0xFF))
            output.append(UInt8((distance >> 8) & 0xFF))

            let encodedMatch = matchLength - minMatch
            if encodedMatch >= 15 {
                token |= 0x0F
                var remainder = encodedMatch - 15
                while remainder >= 255 {
                    output.append(255)
                    remainder -= 255
                }
                output.append(UInt8(remainder))
            } else {
                token |= UInt8(encodedMatch)
            }
            output[tokenIndex] = token

            index += matchLength
            anchor = index
        }

        // Secuencia final: solo literales
        let literalCount = count - anchor
        let tokenIndex = output.count
        output.append(0)
        if literalCount >= 15 {
            output[tokenIndex] = 0xF0
            var remainder = literalCount - 15
            while remainder >= 255 {
                output.append(255)
                remainder -= 255
            }
            output.append(UInt8(remainder))
        } else {
            output[tokenIndex] = UInt8(literalCount) << 4
        }
        if literalCount > 0 {
            output.append(contentsOf: source[anchor..<count])
        }
        return output
    }
}
