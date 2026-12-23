import CBOR

/// Decodes valid, malformed and mutated input, and stops with a trap on the first
/// wrong result. A trap inside the library ends the program the same way, which is
/// what these tests are for: bad bytes must come back as a `CBORError`.
@main
struct EmbeddedTests {
    static func main() {
        roundTripsRFCVectors()
        rejectsTruncatedInput()
        rejectsLengthsBeyondTheInput()
        rejectsDeepNesting()
        boundsMapsInsideKeys()
        handlesDuplicateMapKeys()
        readsIntegersAtTheEdgesOfInt()
        decodesFromEveryContainer()
        describesValuesAndErrors()
        survivesMutatedInput()
        print("passed")
    }

    // MARK: Valid input

    static func roundTripsRFCVectors() {
        for vector in RFCVectors.all {
            let encoded = bytes(fromHex: vector.hex)
            check(decoded(encoded) == vector.value, vector.hex)
            if vector.encodes {
                check(vector.value.encode() == encoded, vector.hex)
            }
        }
    }

    static func decodesFromEveryContainer() {
        let item: [UInt8] = [0x82, 0x01, 0x42, 0xaa, 0xbb]
        let value: CBOR = [1, .byteString([0xaa, 0xbb])]
        let padded = [0xff, 0xff] + item + [0x00]

        check(decoded(item) == value, "array")
        check((try? CBOR.decode(item.span)) == value, "span")
        check((try? CBOR.decode(padded[2..<7])) == value, "slice")
        check(error { try CBOR.decode(padded[2...]) } == .trailingData(remaining: 1, offset: 5), "trailing")

        guard let first = try? CBOR.decodeFirst(padded[2...]) else { fatalError("decodeFirst") }
        check(first.value == value && first.bytesConsumed == 5, "decodeFirst")
    }

    // MARK: Malformed input

    /// No proper prefix of a data item is itself a data item.
    static func rejectsTruncatedInput() {
        for vector in RFCVectors.all {
            let encoded = bytes(fromHex: vector.hex)
            for count in 0..<encoded.count {
                guard case .unexpectedEnd = error({ try CBOR.decode(Array(encoded[..<count])) }) else {
                    fatalError("truncated")
                }
            }
        }
    }

    /// A length is only a claim until the bytes arrive. These claim more than the
    /// input holds, up to more than a 32-bit `Int` can hold.
    static func rejectsLengthsBeyondTheInput() {
        let lengths: [[UInt8]] = [
            [0x1a, 0x7f, 0xff, 0xff, 0xff],                         // Int32.max
            [0x1a, 0x80, 0x00, 0x00, 0x00],                         // Int32.max + 1
            [0x1a, 0xff, 0xff, 0xff, 0xff],                         // UInt32.max
            [0x1b, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00], // UInt32.max + 1
            [0x1b, 0x7f, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff], // Int64.max
            [0x1b, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff], // UInt64.max
        ]
        for length in lengths {
            // Byte string, text string, array and map.
            for major: UInt8 in [2, 3, 4, 5] {
                var item = length
                item[0] = major << 5 | length[0] & 0x1f
                // Where the input ends depends on whether the count fits in `Int`: a
                // string's bytes or an array's first missing element.
                for input in [item, item + [0x01, 0x01]] {
                    guard case .unexpectedEnd = error({ try CBOR.decode(input) }) else { fatalError("length") }
                }
                // The same claim as a chunk of an indefinite-length string.
                if major < 4 {
                    let chunked = [major << 5 | 31] + item + [0x01, 0xff]
                    check(error { try CBOR.decode(chunked) } == .unexpectedEnd(offset: 1), "chunk")
                }
            }
        }
        // Many arrays, one inside the other, that each claim the largest count.
        let greedy = (0..<1_000).flatMap { _ in [0x9a, 0x7f, 0xff, 0xff, 0xff] as [UInt8] }
        guard case .unexpectedEnd = error({ try CBOR.decode(greedy, options: CBORDecodingOptions(maximumDepth: 1_000)) })
        else { fatalError("greedy") }
    }

    static func rejectsDeepNesting() {
        let limit = CBORDecodingOptions.maximumSupportedDepth
        // An array, an indefinite-length array, a map as a key, a map as a value,
        // and a tag.
        let levels: [[UInt8]] = [[0x81], [0x9f], [0xa1], [0xa1, 0x00], [0xc1]]
        for level in levels {
            let deep = (0..<30_000).flatMap { _ in level }
            guard case .maxDepthExceeded(let reported, _) = error({ try CBOR.decode(deep) }) else {
                fatalError("deep nesting")
            }
            // A map as a key stops at the limit for keys, long before the others.
            check(reported == (level == [0xa1] ? 16 : CBORDecodingOptions.default.maximumDepth), "default limit")
            // Asking for more than the library supports changes nothing.
            guard
                case .maxDepthExceeded(let ceiling, _) = error({
                    try CBOR.decode(deep, options: CBORDecodingOptions(maximumDepth: .max))
                })
            else { fatalError("deep nesting") }
            check(ceiling == (level == [0xa1] ? 16 : limit), "ceiling")
        }

        // A value as deep as the default allows decodes, encodes, compares, hashes,
        // prints and is released, whichever container it is made of. Releasing is
        // the part that recurses, on a call stack whose size is the Wasm runtime's
        // choice, and maps take the most of it.
        let depth = CBORDecodingOptions.default.maximumDepth
        for level in [[0x81], [0xa1, 0x00], [0xc1]] as [[UInt8]] {
            let deepest: [UInt8] = (0..<depth).flatMap { _ in level } + [0x00]
            guard let value = decoded(deepest) else { fatalError("deepest") }
            check(value.encode() == deepest, "deepest encode")
            check(decoded(deepest) == value, "deepest equality")
            check(Set([value, .null]).count == 2, "deepest hash")
            check(value.description.utf8.count > depth, "deepest description")
            guard case .maxDepthExceeded(let reported, _) = error({ try CBOR.decode(level + deepest) }) else {
                fatalError("one too deep")
            }
            check(reported == depth, "one too deep")
        }
    }

    /// A map compares and hashes its keys through `Dictionary`, which recurses for
    /// a map inside a key. Without a limit of its own, a few hundred such levels
    /// exhaust the call stack while the outer map is being built.
    static func boundsMapsInsideKeys() {
        // A map whose key is a map whose key is a map, `levels` times: {{{0: 0}: 0}: 0}.
        func key(_ levels: Int) -> [UInt8] {
            [UInt8](repeating: 0xa1, count: levels) + [UInt8](repeating: 0x00, count: levels + 1)
        }
        // The deepest key allowed, twice in one map. Finding the duplicate compares
        // the two all the way down.
        let deepest = key(16)
        let twice = [0xa2] + deepest + [0x00] + deepest + [0x00]
        check(error { try CBOR.decode(twice) } == .duplicateMapKey(offset: 2 + deepest.count), "duplicate deep key")
        guard let value = decoded(key(17)) else { fatalError("key depth") }
        check(value.encode() == key(17), "deep key encode")
        check(decoded(key(17)) == value, "deep key equality")
        check(value.description.utf8.count > 16, "deep key description")

        for levels in [18, 200, 500] {
            check(error { try CBOR.decode(key(levels)) } == .maxDepthExceeded(limit: 16, offset: 17), "key too deep")
        }
        // Inside an array or a tag inside a key is still inside the key.
        let wrapped: [UInt8] = (0..<17).flatMap { _ in [0xa1, 0x81, 0xc1] }
        guard case .maxDepthExceeded(16, _) = error({ try CBOR.decode(wrapped) }) else { fatalError("wrapped key") }
        // Values are not keys: maps nest as values to the general limit.
        let values: [UInt8] = (0..<100).flatMap { _ in [0xa1, 0x00] } + [0x00]
        check(decoded(values) != nil, "maps as values")
    }

    static func handlesDuplicateMapKeys() {
        let lenient = CBORDecodingOptions(rejectDuplicateMapKeys: false)
        // {1: 1, 1: 2}, in definite and in indefinite form.
        for map: [UInt8] in [[0xa2, 0x01, 0x01, 0x01, 0x02], [0xbf, 0x01, 0x01, 0x01, 0x02, 0xff]] {
            check(error { try CBOR.decode(map) } == .duplicateMapKey(offset: 3), "duplicate")
            check((try? CBOR.decode(map, options: lenient)) == [1: 2], "last wins")
        }
        // The same integer in a longer encoding is the same key.
        check(error { try CBOR.decode([0xa2, 0x01, 0x01, 0x18, 0x01, 0x02]) } == .duplicateMapKey(offset: 3), "width")
        // Equal floats of different widths are the same key: 1.5 as half and single.
        let floats: [UInt8] = [0xa2, 0xf9, 0x3e, 0x00, 0x01, 0xfa, 0x3f, 0xc0, 0x00, 0x00, 0x02]
        check(error { try CBOR.decode(floats) } == .duplicateMapKey(offset: 5), "float width")
        // An integer and the float with its value are not: {1: 1, 1.0: 2}.
        check(decoded([0xa2, 0x01, 0x01, 0xf9, 0x3c, 0x00, 0x02])?.mapValue?.count == 2, "1 and 1.0")
        // A duplicate inside a nested map is found too.
        check(
            error { try CBOR.decode([0x81, 0xa2, 0x61, 0x61, 0x01, 0x61, 0x61, 0x02]) } == .duplicateMapKey(offset: 5),
            "nested duplicate"
        )
        // Text keys are compared by their bytes. "é" as U+00E9 and as "e" with
        // U+0301 are two keys, and either one twice is a duplicate.
        let composed: [UInt8] = [0x62, 0xc3, 0xa9]
        let decomposed: [UInt8] = [0x63, 0x65, 0xcc, 0x81]
        check(decoded([0xa2] + composed + [0x01] + decomposed + [0x02])?.mapValue?.count == 2, "two spellings")
        check(error { try CBOR.decode([0xa2] + composed + [0x01] + composed + [0x02]) } == .duplicateMapKey(offset: 5), "same text")
        check(
            error { try CBOR.decode([0xa2] + decomposed + [0x01] + decomposed + [0x02]) } == .duplicateMapKey(offset: 6),
            "same decomposed text"
        )
    }

    // MARK: A 32-bit `Int`

    static func readsIntegersAtTheEdgesOfInt() {
        let max = UInt64(Int.max)
        check(CBOR.unsignedInt(max).intValue == Int.max, "Int.max")
        check(CBOR.unsignedInt(max + 1).intValue == nil, "Int.max + 1")
        check(CBOR.negativeInt(max).intValue == Int.min, "Int.min")
        check(CBOR.negativeInt(max + 1).intValue == nil, "Int.min - 1")
        check(CBOR.unsignedInt(.max).intValue == nil, "UInt64.max")
        check(CBOR.negativeInt(.max).intValue == nil, "-2^64")

        // An index that does not fit in `Int` is out of range, not a trap.
        let array: CBOR = [10, 20]
        check(array[.unsignedInt(1)] == 20, "index")
        check(array[.unsignedInt(2)] == nil, "index past the end")
        check(array[.unsignedInt(max + 1)] == nil, "index past Int.max")
        check(array[.unsignedInt(.max)] == nil, "index of UInt64.max")
        check(array[.negativeInt(0)] == nil, "negative index")

        // Integers keep all 64 bits whatever the width of `Int`.
        for value: CBOR in [.unsignedInt(.max), .negativeInt(.max), .unsignedInt(max + 1), .tagged(CBORTag(.max), 0)] {
            check(decoded(value.encode()) == value, "64-bit integer")
        }
    }

    // MARK: Text

    static func describesValuesAndErrors() {
        let value: CBOR = ["a": [1, -2, 1.5, true, nil], "b": .tagged(.epochDateTime, .byteString([0x01, 0xff]))]
        check(same(value.description, #"{"a": [1, -2, 1.5, true, null], "b": 1(h'01ff')}"#), value.description)
        check(value["a"]?[.unsignedInt(2)]?.doubleValue == 1.5, "subscript")
        check(value["b"] == .tagged(1, .byteString([0x01, 0xff])), "text key")

        // The way the README reads a COSE key.
        let key = decoded(coseKey)
        check(key?[1]?.intValue == 2 && key?[3]?.intValue == -7, "COSE key type and algorithm")
        check(key?[-2]?.bytesValue?.count == 32 && key?[-3]?.bytesValue?.first == 0x22, "COSE coordinates")

        guard let invalid = error({ try CBOR.decode([0x82, 0x01, 0x62, 0xff, 0xff]) }) else { fatalError("utf8") }
        check(invalid == .invalidUTF8(offset: 2), "utf8")
        check(same(invalid.description, "Invalid UTF-8 in the text string at offset 2"), invalid.description)
        // A code point split across two chunks is invalid, though the chunks join
        // into valid UTF-8.
        check(decoded([0x7f, 0x61, 0xc3, 0x61, 0xbc, 0xff]) == nil, "split code point")
        check(decoded([0x7f, 0x62, 0xc3, 0xbc, 0x61, 0x61, 0xff]) == "üa", "chunks")
    }

    // MARK: Mutated input

    /// Whatever the bytes, decoding returns or throws. What does decode is a fixed
    /// point: encoding it and decoding that gives the same value and the same bytes.
    static func survivesMutatedInput() {
        var generator = SeededGenerator()
        var seeds = RFCVectors.all.map { bytes(fromHex: $0.hex) }
        seeds.append(coseKey)
        var accepted = 0
        for round in 0..<300_000 {
            var input = seeds[round % seeds.count]
            for _ in 0...Int.random(in: 0..<3, using: &generator) {
                mutate(&input, using: &generator)
            }
            // Lenient, so that a mutation which repeats a key still reaches the
            // encoder.
            let options = CBORDecodingOptions(rejectDuplicateMapKeys: round % 2 == 0)
            guard let first = try? CBOR.decodeFirst(input, options: options) else { continue }
            check(first.bytesConsumed > 0 && first.bytesConsumed <= input.count, "bytesConsumed")
            accepted += 1

            let encoded = first.value.encode()
            guard let again = decoded(encoded) else { fatalError("encoded value does not decode") }
            check(again == first.value, "fixed point")
            check(again.hashValue == first.value.hashValue, "hash")
            check(again.encode() == encoded, "stable bytes")
            check(!first.value.description.isEmpty, "description")
        }
        // Otherwise the checks above tested nothing.
        check(accepted > 10_000, "too few mutations decode")
    }

    static func mutate(_ input: inout [UInt8], using generator: inout SeededGenerator) {
        // Heads that begin long or nested items, and the break.
        let heads: [UInt8] = [0x1b, 0x3b, 0x5a, 0x5f, 0x7b, 0x7f, 0x9b, 0x9f, 0xbb, 0xbf, 0xdb, 0xf9, 0xfb, 0xff]
        if input.isEmpty {
            input.append(UInt8.random(in: .min ... .max, using: &generator))
            return
        }
        let index = Int.random(in: 0..<input.count, using: &generator)
        switch Int.random(in: 0..<7, using: &generator) {
        case 0: input[index] = UInt8.random(in: .min ... .max, using: &generator)
        case 1: input[index] ^= 1 << UInt8.random(in: 0..<8, using: &generator)
        case 2: input[index] = heads[Int.random(in: 0..<heads.count, using: &generator)]
        case 3: input.remove(at: index)
        case 4: input.insert(UInt8.random(in: .min ... .max, using: &generator), at: index)
        case 5: input.removeSubrange(index...)
        default: input.insert(contentsOf: input[index...].prefix(8), at: index)
        }
    }

    /// An EC2 public key as COSE writes it: a map with integer keys, negative
    /// integers and byte strings.
    static let coseKey: [UInt8] =
        [0xa5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20] + [UInt8](repeating: 0x11, count: 32)
        + [0x22, 0x58, 0x20] + [UInt8](repeating: 0x22, count: 32)

    // MARK: Helpers

    static func decoded(_ input: [UInt8], maximumDepth: Int = 512) -> CBOR? {
        try? CBOR.decode(input, options: CBORDecodingOptions(maximumDepth: maximumDepth))
    }

    /// The error `body` throws, or `nil` if it returns.
    static func error(_ body: () throws -> CBOR) -> CBORError? {
        do {
            _ = try body()
            return nil
        } catch let error as CBORError {
            return error
        } catch {
            fatalError("not a CBORError")
        }
    }

    /// Whether two strings have the same bytes. `==` would need the Unicode data
    /// tables, and this program is linked without them to show that the library
    /// needs none.
    static func same(_ a: String, _ b: String) -> Bool {
        a.utf8.elementsEqual(b.utf8)
    }

    static func check(_ condition: Bool, _ what: @autoclosure () -> String) {
        if !condition {
            // Printed, because `fatalError` takes only a literal in Embedded Swift.
            print("failed: " + what())
            fatalError()
        }
    }
}

/// One entry of `RFCVectors`, which is shared with the library's tests.
struct RFCVector {
    let hex: String
    let value: CBOR
    let encodes: Bool

    init(_ hex: String, _ value: CBOR, encodes: Bool = true) {
        self.hex = hex
        self.value = value
        self.encodes = encodes
    }
}

/// The bytes that `hex` spells. Read from its UTF-8, because walking a string by
/// `Character` needs the Unicode data tables.
func bytes(fromHex hex: String) -> [UInt8] {
    func digit(_ unit: UInt8) -> UInt8 {
        switch unit {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): unit - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): unit - UInt8(ascii: "a") + 10
        default: fatalError("not a hex digit")
        }
    }
    var result: [UInt8] = []
    var high: UInt8?
    for unit in hex.utf8 {
        if let first = high {
            result.append(first << 4 | digit(unit))
            high = nil
        } else {
            high = digit(unit)
        }
    }
    precondition(high == nil, "odd number of hex digits")
    return result
}

/// SplitMix64, so that every run mutates the same way.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15

    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var value = state
        value = (value ^ (value >> 30)) &* 0xbf58_476d_1ce4_e5b9
        value = (value ^ (value >> 27)) &* 0x94d0_49bb_1331_11eb
        return value ^ (value >> 31)
    }
}
