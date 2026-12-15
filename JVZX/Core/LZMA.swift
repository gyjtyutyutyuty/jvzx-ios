import Foundation

/// Códec LZMA1 completo en Swift puro.
///
/// Unity guarda bloques LZMA con una cabecera de propiedades de 5 bytes
/// (1 byte con `(pb * 5 + lp) * 9 + lc` y 4 bytes little endian con el tamaño
/// de diccionario) seguida del flujo LZMA1 crudo. Este archivo implementa el
/// descompresor y el compresor de ese formato, de modo que la app puede leer
/// y volver a escribir bundles LZMA sin depender de librerías externas.

// MARK: - Propiedades

struct LZMAProperties: Equatable {
    var lc: Int = 3
    var lp: Int = 0
    var pb: Int = 2
    var dictionarySize: Int = 1 << 20

    init(lc: Int = 3, lp: Int = 0, pb: Int = 2, dictionarySize: Int = 1 << 20) {
        self.lc = lc
        self.lp = lp
        self.pb = pb
        self.dictionarySize = dictionarySize
    }

    /// Cabecera de 5 bytes tal y como la escribe Unity delante de cada bloque.
    func encoded() -> [UInt8] {
        var output: [UInt8] = [UInt8((pb * 5 + lp) * 9 + lc)]
        var value = UInt32(clamping: max(dictionarySize, 4096))
        for _ in 0..<4 {
            output.append(UInt8(value & 0xFF))
            value >>= 8
        }
        return output
    }

    static func parse(_ bytes: [UInt8]) throws -> LZMAProperties {
        guard bytes.count >= 5 else {
            throw UnityError.compression("LZMA: cabecera de propiedades incompleta")
        }
        let first = Int(bytes[0])
        guard first < 9 * 5 * 5 else {
            throw UnityError.compression("LZMA: byte de propiedades inválido (\(first))")
        }
        var properties = LZMAProperties()
        properties.lc = first % 9
        let rest = first / 9
        properties.lp = rest % 5
        properties.pb = rest / 5
        var dictionary = 0
        var multiplier = 1
        for index in 1...4 {
            dictionary += Int(bytes[index]) * multiplier
            multiplier <<= 8
        }
        properties.dictionarySize = dictionary
        return properties
    }

    var positionStateCount: Int { 1 << pb }

    /// Tamaño de diccionario razonable para un bloque de `size` bytes.
    static func dictionarySize(for size: Int) -> Int {
        var value = 4096
        while value < size && value < (1 << 20) { value <<= 1 }
        return value
    }
}

// MARK: - Codificador de rango (escritura)

final class LZMARangeEncoder {

    private(set) var output: [UInt8] = []
    private var low: UInt64 = 0
    private var range: UInt32 = 0xFFFF_FFFF
    private var cacheSize: Int = 1
    private var cache: UInt8 = 0

    init(capacity: Int = 1 << 16) {
        output.reserveCapacity(capacity)
    }

    private func shiftLow() {
        let carry = UInt8((low >> 32) & 0xFF)
        if carry != 0 || low < 0xFF00_0000 {
            var temp = cache
            var remaining = cacheSize
            repeat {
                output.append(temp &+ carry)
                temp = 0xFF
                remaining -= 1
            } while remaining != 0
            cache = UInt8((low >> 24) & 0xFF)
            cacheSize = 0
        }
        cacheSize += 1
        low = (low & 0x00FF_FFFF) << 8
    }

    private func normalize() {
        while range < 0x0100_0000 {
            range <<= 8
            shiftLow()
        }
    }

    func encodeBit(_ probabilities: inout [UInt16], _ index: Int, _ bit: Int) {
        let probability = probabilities[index]
        let bound = (range >> 11) &* UInt32(probability)
        if bit == 0 {
            range = bound
            probabilities[index] = probability &+ ((2048 &- probability) >> 5)
        } else {
            low &+= UInt64(bound)
            range &-= bound
            probabilities[index] = probability &- (probability >> 5)
        }
        normalize()
    }

    func encodeDirectBits(_ value: UInt32, _ count: Int) {
        guard count > 0 else { return }
        var index = count - 1
        while index >= 0 {
            range >>= 1
            if (value >> UInt32(index)) & 1 == 1 {
                low &+= UInt64(range)
            }
            normalize()
            index -= 1
        }
    }

    func encodeBitTree(_ probabilities: inout [UInt16], base: Int, symbol: Int, bits: Int) {
        var model = 1
        var index = bits - 1
        while index >= 0 {
            let bit = (symbol >> index) & 1
            encodeBit(&probabilities, base + model, bit)
            model = (model << 1) | bit
            index -= 1
        }
    }

    func encodeBitTreeReverse(_ probabilities: inout [UInt16], base: Int, symbol: Int, bits: Int) {
        var model = 1
        var index = 0
        while index < bits {
            let bit = (symbol >> index) & 1
            encodeBit(&probabilities, base + model, bit)
            model = (model << 1) | bit
            index += 1
        }
    }

    func finish() -> [UInt8] {
        for _ in 0..<5 { shiftLow() }
        return output
    }
}

// MARK: - Descompresor de rango (lectura)

final class LZMARangeDecoder {

    private let input: [UInt8]
    private var cursor: Int = 0
    private var range: UInt32 = 0xFFFF_FFFF
    private var code: UInt32 = 0

    init(_ input: [UInt8]) {
        self.input = input
        for _ in 0..<5 {
            code = (code << 8) | UInt32(nextByte())
        }
    }

    private func nextByte() -> UInt8 {
        if cursor < input.count {
            let byte = input[cursor]
            cursor += 1
            return byte
        }
        cursor += 1
        return 0
    }

    private func normalize() {
        if range < 0x0100_0000 {
            range <<= 8
            code = (code << 8) | UInt32(nextByte())
        }
    }

    func decodeBit(_ probabilities: inout [UInt16], _ index: Int) -> Int {
        let probability = probabilities[index]
        let bound = (range >> 11) &* UInt32(probability)
        let bit: Int
        if code < bound {
            range = bound
            probabilities[index] = probability &+ ((2048 &- probability) >> 5)
            bit = 0
        } else {
            range &-= bound
            code &-= bound
            probabilities[index] = probability &- (probability >> 5)
            bit = 1
        }
        normalize()
        return bit
    }

    func decodeDirectBits(_ count: Int) -> UInt32 {
        guard count > 0 else { return 0 }
        var result: UInt32 = 0
        for _ in 0..<count {
            range >>= 1
            var bit: UInt32 = 0
            if code >= range {
                code &-= range
                bit = 1
            }
            normalize()
            result = (result << 1) | bit
        }
        return result
    }

    func decodeBitTree(_ probabilities: inout [UInt16], base: Int, bits: Int) -> Int {
        var model = 1
        for _ in 0..<bits {
            let bit = decodeBit(&probabilities, base + model)
            model = (model << 1) | bit
        }
        return model - (1 << bits)
    }

    func decodeBitTreeReverse(_ probabilities: inout [UInt16], base: Int, bits: Int) -> Int {
        var model = 1
        var symbol = 0
        for index in 0..<bits {
            let bit = decodeBit(&probabilities, base + model)
            model = (model << 1) | bit
            symbol |= bit << index
        }
        return symbol
    }
}

// MARK: - Tamaños del modelo

private enum LZMAModelSizes {
    static let states = 12
    static let maxPositionStates = 16
    static let positionSlots = 4 * 64
    static let alignBits = 16
    static let endPositionModel = 14
    static let fullDistances = 128
}

private func lzmaModelArray(_ count: Int) -> [UInt16] {
    [UInt16](repeating: 1024, count: count)
}

// MARK: - Descompresión

enum LZMADecoder {

    static let isAvailable = true

    /// Descomprime un bloque de Unity: `propiedades(5) + flujo LZMA1`.
    static func decompress(_ source: [UInt8], expectedSize: Int) throws -> [UInt8] {
        let properties = try LZMAProperties.parse(source)
        let payload = Array(source.dropFirst(5))
        return try decompressRaw(payload, properties: properties, expectedSize: expectedSize)
    }

    static func decompressRaw(_ payload: [UInt8], properties: LZMAProperties,
                              expectedSize: Int?) throws -> [UInt8] {
        guard payload.count >= 5 else {
            throw UnityError.compression("LZMA: flujo demasiado corto")
        }
        let lc = properties.lc
        let lp = properties.lp
        let pb = properties.pb
        guard lc <= 8, lp <= 4, pb <= 4 else {
            throw UnityError.compression("LZMA: parámetros fuera de rango (lc=\(lc) lp=\(lp) pb=\(pb))")
        }

        let decoder = LZMARangeDecoder(payload)
        let positionMask = (1 << pb) - 1
        let literalMask = (1 << lp) - 1

        var isMatch = lzmaModelArray(LZMAModelSizes.states << pb)
        var isRep = lzmaModelArray(LZMAModelSizes.states)
        var isRepG0 = lzmaModelArray(LZMAModelSizes.states)
        var isRepG1 = lzmaModelArray(LZMAModelSizes.states)
        var isRepG2 = lzmaModelArray(LZMAModelSizes.states)
        var isRep0Long = lzmaModelArray(LZMAModelSizes.states << pb)
        var literal = lzmaModelArray(0x300 << (lc + lp))
        var posSlot = lzmaModelArray(LZMAModelSizes.positionSlots)
        var posDecoders = lzmaModelArray(LZMAModelSizes.fullDistances - LZMAModelSizes.endPositionModel + 1)
        var align = lzmaModelArray(LZMAModelSizes.alignBits)

        var lengthChoice = lzmaModelArray(1)
        var lengthChoice2 = lzmaModelArray(1)
        var lengthLow = lzmaModelArray(LZMAModelSizes.maxPositionStates * 8)
        var lengthMid = lzmaModelArray(LZMAModelSizes.maxPositionStates * 8)
        var lengthHigh = lzmaModelArray(256)

        var repLengthChoice = lzmaModelArray(1)
        var repLengthChoice2 = lzmaModelArray(1)
        var repLengthLow = lzmaModelArray(LZMAModelSizes.maxPositionStates * 8)
        var repLengthMid = lzmaModelArray(LZMAModelSizes.maxPositionStates * 8)
        var repLengthHigh = lzmaModelArray(256)

        var state = 0
        var rep0 = 0
        var rep1 = 0
        var rep2 = 0
        var rep3 = 0

        var output = [UInt8]()
        output.reserveCapacity(expectedSize ?? (payload.count * 4))

        func decodeLength(_ useRep: Bool, _ positionState: Int) -> Int {
            let first = useRep
                ? decoder.decodeBit(&repLengthChoice, 0)
                : decoder.decodeBit(&lengthChoice, 0)
            if first == 0 {
                return useRep
                    ? decoder.decodeBitTree(&repLengthLow, base: positionState * 8, bits: 3)
                    : decoder.decodeBitTree(&lengthLow, base: positionState * 8, bits: 3)
            }
            let second = useRep
                ? decoder.decodeBit(&repLengthChoice2, 0)
                : decoder.decodeBit(&lengthChoice2, 0)
            if second == 0 {
                return 8 + (useRep
                    ? decoder.decodeBitTree(&repLengthMid, base: positionState * 8, bits: 3)
                    : decoder.decodeBitTree(&lengthMid, base: positionState * 8, bits: 3))
            }
            return 16 + (useRep
                ? decoder.decodeBitTree(&repLengthHigh, base: 0, bits: 8)
                : decoder.decodeBitTree(&lengthHigh, base: 0, bits: 8))
        }

        while true {
            if let expectedSize, output.count >= expectedSize { break }
            if output.count >= 256 * 1024 * 1024 { break }

            let positionState = output.count & positionMask

            let matchBit = decoder.decodeBit(&isMatch, (state << pb) + positionState)
            if matchBit == 0 {
                // Literal
                let previous: UInt8 = output.isEmpty ? 0 : output[output.count - 1]
                let contextBase = 0x300 * (((output.count & literalMask) << lc)
                                           + (lc == 0 ? 0 : Int(previous >> UInt8(8 - lc))))
                var symbol = 1
                if state >= 7, rep0 < output.count {
                    let matchByte = output[output.count - rep0 - 1]
                    var matched = true
                    var bitIndex = 7
                    while bitIndex >= 0 {
                        let matchBitValue = Int((matchByte >> UInt8(bitIndex)) & 1)
                        let bit = decoder.decodeBit(
                            &literal,
                            contextBase + ((1 + matchBitValue) << 8) + symbol)
                        symbol = (symbol << 1) | bit
                        if matchBitValue != bit { matched = false; break }
                        bitIndex -= 1
                    }
                    if !matched {
                        var rest = bitIndex - 1
                        while rest >= 0 {
                            let bit = decoder.decodeBit(&literal, contextBase + symbol)
                            symbol = (symbol << 1) | bit
                            rest -= 1
                        }
                    }
                } else {
                    var bitIndex = 7
                    while bitIndex >= 0 {
                        let bit = decoder.decodeBit(&literal, contextBase + symbol)
                        symbol = (symbol << 1) | bit
                        bitIndex -= 1
                    }
                }
                output.append(UInt8(symbol - 0x100))
                state = state < 4 ? 0 : (state < 10 ? state - 3 : state - 6)
                continue
            }

            let length: Int
            if decoder.decodeBit(&isRep, state) == 1 {
                if output.isEmpty {
                    throw UnityError.compression("LZMA: repetición sin historial")
                }
                if decoder.decodeBit(&isRepG0, state) == 0 {
                    let shortBit = decoder.decodeBit(&isRep0Long, (state << pb) + positionState)
                    if shortBit == 0 {
                        guard rep0 < output.count else {
                            throw UnityError.compression("LZMA: distancia de repetición fuera de rango")
                        }
                        state = state < 7 ? 9 : 11
                        output.append(output[output.count - rep0 - 1])
                        continue
                    }
                    length = decodeLength(true, positionState) + 2
                } else {
                    let distance: Int
                    if decoder.decodeBit(&isRepG1, state) == 0 {
                        distance = rep1
                    } else {
                        if decoder.decodeBit(&isRepG2, state) == 0 {
                            distance = rep2
                        } else {
                            distance = rep3
                            rep3 = rep2
                        }
                        rep2 = rep1
                    }
                    rep1 = rep0
                    rep0 = distance
                    length = decodeLength(true, positionState) + 2
                }
                state = state < 7 ? 8 : 11
            } else {
                rep3 = rep2
                rep2 = rep1
                rep1 = rep0
                length = decodeLength(false, positionState) + 2
                state = state < 7 ? 7 : 10

                let lengthState = min(length - 2, 3)
                let slot = decoder.decodeBitTree(&posSlot, base: lengthState * 64, bits: 6)
                if slot < 4 {
                    rep0 = slot
                } else {
                    let directBits = (slot >> 1) - 1
                    var distance = (2 | (slot & 1)) << directBits
                    if slot < LZMAModelSizes.endPositionModel {
                        distance += decoder.decodeBitTreeReverse(
                            &posDecoders, base: distance - slot, bits: directBits)
                    } else {
                        distance += Int(decoder.decodeDirectBits(directBits - 4)) << 4
                        distance += decoder.decodeBitTreeReverse(&align, base: 0, bits: 4)
                    }
                    rep0 = distance
                }
                if rep0 == 0xFFFF_FFFF {
                    break   // marca de fin de flujo
                }
            }

            guard rep0 < output.count else {
                throw UnityError.compression("LZMA: distancia \(rep0 + 1) mayor que los datos disponibles")
            }
            if let expectedSize, output.count + length > expectedSize + 273 {
                throw UnityError.compression("LZMA: el flujo excede el tamaño esperado")
            }
            let start = output.count - rep0 - 1
            for offset in 0..<length {
                output.append(output[start + offset])
            }
        }

        if let expectedSize, output.count != expectedSize {
            throw UnityError.compression(
                "LZMA: tamaño final \(output.count) != esperado \(expectedSize)")
        }
        return output
    }
}

// MARK: - Compresión

enum LZMAEncoder {

    static let isAvailable = true
    static let unavailableReason = ""

    /// Comprime datos en el formato de bloque de Unity:
    /// `propiedades(5) + flujo LZMA1 + marca de fin`.
    static func compress(_ source: [UInt8], properties: LZMAProperties? = nil) -> [UInt8] {
        var settings = properties ?? LZMAProperties()
        if properties == nil {
            settings.dictionarySize = LZMAProperties.dictionarySize(for: source.count)
        }
        let body = compressRaw(source, properties: settings)
        return settings.encoded() + body
    }

    static func compressRaw(_ source: [UInt8], properties: LZMAProperties) -> [UInt8] {
        LZMAEncoderEngine(data: source, properties: properties).run()
    }
}

/// Codificador LZMA1 con búsqueda de coincidencias por cadenas de hash y
/// decisión codiciosa (equivalente al modo "fast" del SDK de referencia:
/// produce flujos válidos con una relación de compresión algo menor que el
/// algoritmo óptimo, pero mucho más rápido en un iPhone).
private final class LZMAEncoderEngine {

    private let data: [UInt8]
    private let properties: LZMAProperties
    private let rangeEncoder: LZMARangeEncoder
    private let positionMask: Int
    private let literalMask: Int

    private var isMatch: [UInt16]
    private var isRep: [UInt16]
    private var isRepG0: [UInt16]
    private var isRepG1: [UInt16]
    private var isRepG2: [UInt16]
    private var isRep0Long: [UInt16]
    private var literal: [UInt16]
    private var posSlot: [UInt16]
    private var posDecoders: [UInt16]
    private var align: [UInt16]
    private var lengthChoice = lzmaModelArray(1)
    private var lengthChoice2 = lzmaModelArray(1)
    private var lengthLow: [UInt16]
    private var lengthMid: [UInt16]
    private var lengthHigh = lzmaModelArray(256)
    private var repLengthChoice = lzmaModelArray(1)
    private var repLengthChoice2 = lzmaModelArray(1)
    private var repLengthLow: [UInt16]
    private var repLengthMid: [UInt16]
    private var repLengthHigh = lzmaModelArray(256)

    private var state = 0
    private var reps = [0, 0, 0, 0]

    private var head: [Int32]
    private var chain: [Int32]
    private let hashBits = 16
    private let maxMatchLength = 273
    private let chainLimit: Int

    init(data: [UInt8], properties: LZMAProperties) {
        self.data = data
        self.properties = properties
        self.rangeEncoder = LZMARangeEncoder(capacity: max(data.count / 2, 1 << 16))
        self.positionMask = (1 << properties.pb) - 1
        self.literalMask = (1 << properties.lp) - 1

        isMatch = lzmaModelArray(LZMAModelSizes.states << properties.pb)
        isRep = lzmaModelArray(LZMAModelSizes.states)
        isRepG0 = lzmaModelArray(LZMAModelSizes.states)
        isRepG1 = lzmaModelArray(LZMAModelSizes.states)
        isRepG2 = lzmaModelArray(LZMAModelSizes.states)
        isRep0Long = lzmaModelArray(LZMAModelSizes.states << properties.pb)
        literal = lzmaModelArray(0x300 << (properties.lc + properties.lp))
        posSlot = lzmaModelArray(LZMAModelSizes.positionSlots)
        posDecoders = lzmaModelArray(LZMAModelSizes.fullDistances - LZMAModelSizes.endPositionModel + 1)
        align = lzmaModelArray(LZMAModelSizes.alignBits)
        lengthLow = lzmaModelArray(LZMAModelSizes.maxPositionStates * 8)
        lengthMid = lzmaModelArray(LZMAModelSizes.maxPositionStates * 8)
        repLengthLow = lzmaModelArray(LZMAModelSizes.maxPositionStates * 8)
        repLengthMid = lzmaModelArray(LZMAModelSizes.maxPositionStates * 8)

        head = [Int32](repeating: -1, count: 1 << hashBits)
        chain = [Int32](repeating: -1, count: max(data.count, 1))
        chainLimit = data.count > (1 << 20) ? 32 : 64
    }

    // MARK: Búsqueda de coincidencias

    private func hashValue(at position: Int) -> Int {
        let a = UInt32(data[position])
        let b = UInt32(data[position + 1])
        let c = UInt32(data[position + 2])
        let value = (a << 16) | (b << 8) | c
        return Int((value &* 2_654_435_761) >> UInt32(32 - hashBits))
    }

    private func insert(_ position: Int) {
        guard position + 2 < data.count else { return }
        let hash = hashValue(at: position)
        chain[position] = head[hash]
        head[hash] = Int32(position)
    }

    private func matchLength(at candidate: Int, position: Int, limit: Int) -> Int {
        var length = 0
        while length < limit && data[candidate + length] == data[position + length] {
            length += 1
        }
        return length
    }

    private func findBestMatch(at position: Int) -> (length: Int, distance: Int) {
        guard position + 2 < data.count else { return (0, 0) }
        let limit = min(maxMatchLength, data.count - position)
        if limit < 2 { return (0, 0) }
        var bestLength = 0
        var bestDistance = 0
        var candidate = Int(head[hashValue(at: position)])
        var remaining = chainLimit
        let minimum = max(0, position - properties.dictionarySize)
        while candidate >= minimum && candidate >= 0 && remaining > 0 {
            if bestLength > 0 && candidate + bestLength < data.count {
                if data[candidate + bestLength] != data[position + bestLength] {
                    candidate = Int(chain[candidate])
                    remaining -= 1
                    continue
                }
            }
            let length = matchLength(at: candidate, position: position, limit: limit)
            if length > bestLength {
                bestLength = length
                bestDistance = position - candidate
                if length >= limit { break }
            }
            candidate = Int(chain[candidate])
            remaining -= 1
        }
        return (bestLength, bestDistance)
    }

    private func repLength(index: Int, position: Int) -> Int {
        let distance = reps[index]
        let start = position - distance - 1
        guard start >= 0 else { return 0 }
        let limit = min(maxMatchLength, data.count - position)
        var length = 0
        while length < limit && data[start + length] == data[position + length] {
            length += 1
        }
        return length
    }

    // MARK: Codificación de símbolos

    private func encodeLength(_ length: Int, positionState: Int, isRep: Bool) {
        let value = length - 2
        if isRep {
            if value < 8 {
                rangeEncoder.encodeBit(&repLengthChoice, 0, 0)
                rangeEncoder.encodeBitTree(&repLengthLow, base: positionState * 8, symbol: value, bits: 3)
            } else if value < 16 {
                rangeEncoder.encodeBit(&repLengthChoice, 0, 1)
                rangeEncoder.encodeBit(&repLengthChoice2, 0, 0)
                rangeEncoder.encodeBitTree(&repLengthMid, base: positionState * 8, symbol: value - 8, bits: 3)
            } else {
                rangeEncoder.encodeBit(&repLengthChoice, 0, 1)
                rangeEncoder.encodeBit(&repLengthChoice2, 0, 1)
                rangeEncoder.encodeBitTree(&repLengthHigh, base: 0, symbol: value - 16, bits: 8)
            }
        } else {
            if value < 8 {
                rangeEncoder.encodeBit(&lengthChoice, 0, 0)
                rangeEncoder.encodeBitTree(&lengthLow, base: positionState * 8, symbol: value, bits: 3)
            } else if value < 16 {
                rangeEncoder.encodeBit(&lengthChoice, 0, 1)
                rangeEncoder.encodeBit(&lengthChoice2, 0, 0)
                rangeEncoder.encodeBitTree(&lengthMid, base: positionState * 8, symbol: value - 8, bits: 3)
            } else {
                rangeEncoder.encodeBit(&lengthChoice, 0, 1)
                rangeEncoder.encodeBit(&lengthChoice2, 0, 1)
                rangeEncoder.encodeBitTree(&lengthHigh, base: 0, symbol: value - 16, bits: 8)
            }
        }
    }

    private func encodeDistance(_ distance: Int, length: Int) {
        let lengthState = min(length - 2, 3)
        let slot = LZMAEncoderEngine.positionSlot(for: distance)
        rangeEncoder.encodeBitTree(&posSlot, base: lengthState * 64, symbol: slot, bits: 6)
        guard slot >= 4 else { return }
        let directBits = (slot >> 1) - 1
        let base = (2 | (slot & 1)) << directBits
        if slot < LZMAModelSizes.endPositionModel {
            rangeEncoder.encodeBitTreeReverse(
                &posDecoders, base: base - slot, symbol: distance - base, bits: directBits)
        } else {
            rangeEncoder.encodeDirectBits(UInt32((distance - base) >> 4), directBits - 4)
            rangeEncoder.encodeBitTreeReverse(&align, base: 0, symbol: (distance - base) & 15, bits: 4)
        }
    }

    static func positionSlot(for distance: Int) -> Int {
        if distance < 4 { return distance }
        var value = distance
        var log = 0
        while value > 1 {
            value >>= 1
            log += 1
        }
        guard log >= 1 else { return 0 }
        return (log << 1) + ((distance >> (log - 1)) & 1)
    }

    private func encodeLiteral(at position: Int, positionState: Int) {
        rangeEncoder.encodeBit(&isMatch, (state << properties.pb) + positionState, 0)
        let previous: UInt8 = position > 0 ? data[position - 1] : 0
        let lc = properties.lc
        let contextBase = 0x300 * (((position & literalMask) << lc)
                                   + (lc == 0 ? 0 : Int(previous >> UInt8(8 - lc))))
        let value = data[position]
        if state >= 7, reps[0] < position {
            let matchByte = data[position - reps[0] - 1]
            var symbol = 1
            var matched = true
            var bitIndex = 7
            while bitIndex >= 0 {
                let matchBitValue = Int((matchByte >> UInt8(bitIndex)) & 1)
                let bit = Int((value >> UInt8(bitIndex)) & 1)
                rangeEncoder.encodeBit(&literal, contextBase + ((1 + matchBitValue) << 8) + symbol, bit)
                symbol = (symbol << 1) | bit
                if matchBitValue != bit { matched = false; break }
                bitIndex -= 1
            }
            if !matched {
                var rest = bitIndex - 1
                while rest >= 0 {
                    let bit = Int((value >> UInt8(rest)) & 1)
                    rangeEncoder.encodeBit(&literal, contextBase + symbol, bit)
                    symbol = (symbol << 1) | bit
                    rest -= 1
                }
            }
        } else {
            var symbol = 1
            var bitIndex = 7
            while bitIndex >= 0 {
                let bit = Int((value >> UInt8(bitIndex)) & 1)
                rangeEncoder.encodeBit(&literal, contextBase + symbol, bit)
                symbol = (symbol << 1) | bit
                bitIndex -= 1
            }
        }
        state = state < 4 ? 0 : (state < 10 ? state - 3 : state - 6)
    }

    private func encodeMatch(distance: Int, length: Int, positionState: Int) {
        rangeEncoder.encodeBit(&isMatch, (state << properties.pb) + positionState, 1)
        rangeEncoder.encodeBit(&isRep, state, 0)
        state = state < 7 ? 7 : 10
        encodeLength(length, positionState: positionState, isRep: false)
        encodeDistance(distance, length: length)
        reps[3] = reps[2]
        reps[2] = reps[1]
        reps[1] = reps[0]
        reps[0] = distance
    }

    private func encodeRepMatch(index: Int, length: Int, positionState: Int) {
        rangeEncoder.encodeBit(&isMatch, (state << properties.pb) + positionState, 1)
        rangeEncoder.encodeBit(&isRep, state, 1)
        if index == 0 {
            rangeEncoder.encodeBit(&isRepG0, state, 0)
            rangeEncoder.encodeBit(&isRep0Long, (state << properties.pb) + positionState, 1)
        } else {
            rangeEncoder.encodeBit(&isRepG0, state, 1)
            if index == 1 {
                rangeEncoder.encodeBit(&isRepG1, state, 0)
            } else {
                rangeEncoder.encodeBit(&isRepG1, state, 1)
                rangeEncoder.encodeBit(&isRepG2, state, index == 2 ? 0 : 1)
            }
            let distance = reps[index]
            if index >= 2 {
                reps[index] = reps[index - 1]
                if index == 3 { reps[2] = reps[1] }
            }
            reps[1] = reps[0]
            reps[0] = distance
        }
        state = state < 7 ? 8 : 11
        encodeLength(length, positionState: positionState, isRep: true)
    }

    private func encodeShortRep(positionState: Int) {
        rangeEncoder.encodeBit(&isMatch, (state << properties.pb) + positionState, 1)
        rangeEncoder.encodeBit(&isRep, state, 1)
        rangeEncoder.encodeBit(&isRepG0, state, 0)
        rangeEncoder.encodeBit(&isRep0Long, (state << properties.pb) + positionState, 0)
        state = state < 7 ? 9 : 11
    }

    private func writeEndMarker(positionState: Int) {
        rangeEncoder.encodeBit(&isMatch, (state << properties.pb) + positionState, 1)
        rangeEncoder.encodeBit(&isRep, state, 0)
        state = state < 7 ? 7 : 10
        encodeLength(2, positionState: positionState, isRep: false)
        rangeEncoder.encodeBitTree(&posSlot, base: 0, symbol: 63, bits: 6)
        rangeEncoder.encodeDirectBits(0x03FF_FFFF, 26)
        rangeEncoder.encodeBitTreeReverse(&align, base: 0, symbol: 15, bits: 4)
    }

    func run() -> [UInt8] {
        let count = data.count
        if count == 0 {
            writeEndMarker(positionState: 0)
            return rangeEncoder.finish()
        }

        var position = 0
        while position < count {
            let positionState = position & positionMask

            // 1) Coincidencias con las cuatro distancias recientes.
            var bestRepLength = 0
            var bestRepIndex = -1
            var index = 0
            while index < 4 {
                let length = repLength(index: index, position: position)
                if length > bestRepLength {
                    bestRepLength = length
                    bestRepIndex = index
                }
                index += 1
            }

            // 2) Coincidencia nueva en el diccionario.
            let match = findBestMatch(at: position)

            // 3) Decisión codiciosa.
            if bestRepLength >= 2 && bestRepIndex >= 0 && bestRepLength + 1 >= match.length {
                insert(position)
                encodeRepMatch(index: bestRepIndex, length: bestRepLength, positionState: positionState)
                var offset = 1
                while offset < bestRepLength {
                    insert(position + offset)
                    offset += 1
                }
                position += bestRepLength
            } else if match.length >= 2 && match.distance > 0 {
                insert(position)
                encodeMatch(distance: match.distance - 1, length: match.length,
                            positionState: positionState)
                var offset = 1
                while offset < match.length {
                    insert(position + offset)
                    offset += 1
                }
                position += match.length
            } else if reps[0] < position && data[position] == data[position - reps[0] - 1] {
                insert(position)
                encodeShortRep(positionState: positionState)
                position += 1
            } else {
                insert(position)
                encodeLiteral(at: position, positionState: positionState)
                position += 1
            }
        }

        writeEndMarker(positionState: count & positionMask)
        return rangeEncoder.finish()
    }
}
