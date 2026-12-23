import Testing
import CBOR

// A map whose key is a map whose key is a map, `levels` times: {{{0: 0}: 0}: 0}.
private func nestedKeys(_ levels: Int) -> [UInt8] {
    [UInt8](repeating: 0xa1, count: levels) + [UInt8](repeating: 0x00, count: levels + 1)
}

// `Dictionary` compares and hashes a key that holds a map by calling back into
// `==` and `hash(into:)`, once per level. Before the limit, the 2,005 bytes of two
// 500-level keys in one map overflowed a 512 KB stack inside `CBOR.decode`.
@Suite("Maps inside map keys")
struct KeyDepthTests {
    @Test("Keys nest to the limit")
    func atLimit() throws {
        let bytes = nestedKeys(17)
        let value = try CBOR.decode(bytes)
        #expect(value.encode() == bytes)
        #expect(try CBOR.decode(bytes) == value)
    }

    @Test("A deeper key is refused, whatever maximumDepth says", arguments: [18, 200, 500, 1000])
    func pastLimit(levels: Int) {
        for options in [CBORDecodingOptions.default, CBORDecodingOptions(maximumDepth: .max)] {
            #expect(throws: CBORError.maxDepthExceeded(limit: 16, offset: 17)) {
                try CBOR.decode(nestedKeys(levels), options: options)
            }
        }
    }

    @Test("Two equal keys at the limit are compared and found to be duplicates")
    func duplicateAtLimit() {
        let key = nestedKeys(16)
        #expect(throws: CBORError.duplicateMapKey(offset: 2 + key.count)) {
            try CBOR.decode([0xa2] + key + [0x00] + key + [0x00])
        }
    }

    @Test("An array or a tag inside a key is still inside the key")
    func wrappedKeys() {
        let bytes: [UInt8] = (0..<17).flatMap { _ in [0xa1, 0x81, 0xc1] }
        #expect(throws: CBORError.maxDepthExceeded(limit: 16, offset: 49)) {
            try CBOR.decode(bytes)
        }
    }

    @Test("Maps as values are bounded only by maximumDepth")
    func valuesAreNotKeys() throws {
        let bytes: [UInt8] = (0..<400).flatMap { _ in [0xa1, 0x00] } + [0x00]
        _ = try CBOR.decode(bytes)
    }
}
