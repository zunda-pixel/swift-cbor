// Embedded Swift has no `Codable`, so this file compiles to nothing there. Use the
// `CBOR` value model instead.
#if !hasFeature(Embedded)
#if FoundationSupport
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
#endif

/// Encodes Swift `Encodable` values to CBOR bytes, mirroring `JSONEncoder`.
///
/// ```swift
/// let bytes = try CBOREncoder().encode(myValue)
/// ```
///
/// Output is stable for the same value: map keys are sorted. Floating-point
/// values retain their declared width rather than using the shortest width.
/// Keyed `Codable` containers write text keys, including integer `CodingKey`s.
/// `[UInt8]` encodes as a byte string rather than an array of integers.
///
/// With the `FoundationSupport` trait (the default), two Foundation types get a
/// native CBOR form rather than their own `Encodable` conformance:
///
/// - `Data` encodes as a byte string.
/// - `Date` encodes as an epoch-based date/time (tag 1, RFC 8949 §3.4.2): seconds
///   since 1970-01-01T00:00Z, as an integer when the date is a whole second and
///   as a double otherwise.
public struct CBOREncoder: Sendable {
    /// Context available to every `Encodable` value through `Encoder.userInfo`.
    ///
    /// These values are not written to CBOR bytes unless custom `Encodable` code
    /// uses them. Values must conform to `Sendable` so the encoder can be shared
    /// across concurrency domains.
    public var userInfo: [CodingUserInfoKey: any Sendable]

    /// Create an encoder.
    public init() {
        self.userInfo = [:]
    }

    /// Create an encoder with context for custom `Encodable` implementations.
    public init(userInfo: [CodingUserInfoKey: any Sendable]) {
        self.userInfo = userInfo
    }

    /// Encode a value to CBOR bytes.
    public func encode<T: Encodable>(_ value: T) throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(64)
        // Metatype comparisons rather than `as?` casts: in the unspecialized
        // generic code Codable runs through, a failed dynamic cast is the slower
        // of the two, and nearly every value fails both.
        if T.self == [UInt8].self {
            let bytes = value as! [UInt8]
            appendTypedArgument(major: 2, UInt64(bytes.count), to: &out)
            out.append(contentsOf: bytes)
            return out
        }
        #if FoundationSupport
        if T.self == Data.self {
            let data = value as! Data
            appendTypedArgument(major: 2, UInt64(data.count), to: &out)
            out.append(contentsOf: data)
            return out
        }
        if T.self == Date.self {
            dateNode(value).write(to: &out)
            return out
        }
        #endif
        if let node = scalarNode(value) {
            node.write(to: &out)
            return out
        }
        // Encoder.userInfo is specified as [CodingUserInfoKey: Any]. Convert
        // once per encode, then share that dictionary with all nested encoders.
        // Without any, every encoder and container holds `nil` and pays nothing
        // for it.
        let protocolUserInfo = userInfo.isEmpty ? nil : protocolUserInfo(userInfo)
        let encoder = _CBOREncoder(userInfo: protocolUserInfo)
        try value.encode(to: encoder)
        encoder.write(to: &out)
        return out
    }
}

/// `userInfo` as `Encoder.userInfo` types it. Kept out of line: inlined, its
/// generic setup runs on every encode, even one without any `userInfo`.
@inline(never)
private func protocolUserInfo(
    _ userInfo: [CodingUserInfoKey: any Sendable]
) -> [CodingUserInfoKey: Any] {
    userInfo.mapValues { $0 as Any }
}

// MARK: - Intermediate node
//
// The containers build a shallow tree of nodes as the value is encoded, then write
// their CBOR bytes directly into the output buffer in a single pass — there is no
// intermediate `CBOR` value tree and no second traversal.

private enum EncodingNode {
    case scalar(CBOR)
    /// A tag around a leaf value, such as a `Date`'s tag 1.
    case taggedScalar(CBORTag, CBOR)
    case container(any EncodingContainerNode)

    func write(to out: inout [UInt8]) {
        switch self {
        // A `.scalar` node is always a leaf CBOR value, so it can be written directly
        // without spinning up the iterative encoder's work stack.
        case .scalar(let value):
            value.appendScalarBytes(to: &out)
        case .taggedScalar(let tag, let value):
            appendTypedArgument(major: 6, tag.rawValue, to: &out)
            value.appendScalarBytes(to: &out)
        case .container(let node):
            node.write(to: &out)
        }
    }

    #if FoundationSupport
    /// A `Date` as tag 1 epoch time: whole seconds as an integer, so they encode
    /// compactly and decode exactly, and anything else as a double.
    static func date(_ date: Date) -> EncodingNode {
        let seconds = date.timeIntervalSince1970
        if let whole = Int64(exactly: seconds) {
            return .taggedScalar(.epochDateTime, cborFromSigned(whole))
        }
        return .taggedScalar(.epochDateTime, .double(seconds))
    }
    #endif
}

private protocol EncodingContainerNode: AnyObject {
    func write(to out: inout [UInt8])
}

// MARK: - Scalar conversions

private func cborFromSigned(_ value: Int64) -> CBOR {
    value < 0 ? .negativeInt(~UInt64(bitPattern: value)) : .unsignedInt(UInt64(value))
}

/// Keep the final key separate until custom `Encodable` code asks for its path.
/// This avoids allocating a path array for every element of an encoded array.
private struct EncodingPath {
    var prefix: [any CodingKey] = []
    var index: Int? = nil

    var codingPath: [any CodingKey] {
        guard let index else { return prefix }
        var keys = prefix
        keys.append(EncodingPathKey.index(index))
        return keys
    }

    /// This path and then `key`, built in one allocation: `codingPath + [key]`
    /// costs up to four for a key below an array element.
    func appending(_ key: any CodingKey) -> EncodingPath {
        var keys: [any CodingKey] = []
        keys.reserveCapacity(prefix.count + 2)
        keys.append(contentsOf: prefix)
        if let index { keys.append(EncodingPathKey.index(index)) }
        keys.append(key)
        return EncodingPath(prefix: keys)
    }

    func appendingIndex(_ index: Int) -> EncodingPath {
        EncodingPath(prefix: codingPath, index: index)
    }
}

private enum EncodingPathKey: CodingKey {
    case index(Int)
    case superclass

    var stringValue: String {
        switch self {
        case .index(let index): "Index \(index)"
        case .superclass: "super"
        }
    }

    var intValue: Int? {
        if case .index(let index) = self { return index }
        return nil
    }

    init?(stringValue: String) { return nil }
    init?(intValue: Int) { self = .index(intValue) }
}

#if FoundationSupport
/// The node for `value`, which is a `Date`. Kept out of line: `Date`'s size is
/// only known at run time, so the stack space for one would otherwise be set up
/// on every call that checks for it.
@inline(never)
private func dateNode<T>(_ value: T) -> EncodingNode {
    .date(value as! Date)
}
#endif

/// The node for `value` if it is an `Int`, `String`, `Double`, `Float` or
/// `Bool`, the scalars arrays and dictionaries hold most often, or `nil`.
///
/// Arrays and dictionaries encode every element through the generic
/// `encode(_:)`, even an `Int`, and the general route gives each one an encoder
/// and a container of its own. These types encode as one value through their
/// single-value container, so building that value here gives the same bytes
/// with two allocations fewer per element.
@inline(__always)
private func scalarNode<T: Encodable>(_ value: T) -> EncodingNode? {
    if T.self == Int.self { return .scalar(cborFromSigned(Int64(value as! Int))) }
    if T.self == String.self { return .scalar(.textString(value as! String)) }
    if T.self == Double.self { return .scalar(.double(value as! Double)) }
    if T.self == Float.self { return .scalar(.float(value as! Float)) }
    if T.self == Bool.self { return .scalar(.bool(value as! Bool)) }
    return nil
}

/// Encode a nested `Encodable` value into a node, special-casing the commonest
/// scalars, `[UInt8]`, `Data` and `Date`. `path` is only built for the values
/// that need an encoder of their own.
private func boxNode<T: Encodable>(
    _ value: T, path: @autoclosure () -> EncodingPath, userInfo: [CodingUserInfoKey: Any]?
) throws -> EncodingNode {
    if let node = scalarNode(value) {
        return node
    }
    if T.self == [UInt8].self {
        return .scalar(.byteString(value as! [UInt8]))
    }
    #if FoundationSupport
    if T.self == Data.self {
        return .scalar(.byteString([UInt8](value as! Data)))
    }
    if T.self == Date.self {
        return dateNode(value)
    }
    #endif
    let encoder = _CBOREncoder(path: path(), userInfo: userInfo)
    try value.encode(to: encoder)
    return encoder.asNode
}

/// Write a keyed container's entries as a CBOR map, sorted into RFC 8949 §4.2.1
/// canonical order. Keys are encoded once into a shared scratch
/// buffer and sorted by byte range — no per-key allocation, no per-value buffering.
///
/// A key encoded more than once keeps only its last value, as with `JSONEncoder`.
/// Writing every entry would produce a map with a duplicate key, which is not
/// valid CBOR and which a strict decoder rejects.
private func writeMap(
    _ entries: [(key: CBOR, node: EncodingNode)],
    to out: inout [UInt8]
) {
    // Keyed-container keys are always text-string scalars, so they can be written
    // with `appendScalarBytes` (no work stack).
    var keyBytes: [UInt8] = []
    var ranges: [(start: Int, end: Int, index: Int)] = []
    ranges.reserveCapacity(entries.count)
    for (index, entry) in entries.enumerated() {
        let start = keyBytes.count
        entry.key.appendScalarBytes(to: &keyBytes)
        ranges.append((start, keyBytes.count, index))
    }
    // Repeats of a key sort next to each other, in the order they were written,
    // so the write that wins is the last of its run.
    ranges.sort {
        let order = compareKeyRanges(keyBytes, $0.start, $0.end, $1.start, $1.end)
        return order != 0 ? order < 0 : $0.index < $1.index
    }
    var kept = 0
    for position in ranges.indices {
        let range = ranges[position]
        if position + 1 < ranges.count {
            let next = ranges[position + 1]
            if compareKeyRanges(keyBytes, range.start, range.end, next.start, next.end) == 0 {
                continue // overwritten by a later write of the same key
            }
        }
        ranges[kept] = range
        kept += 1
    }
    ranges.removeLast(ranges.count - kept)

    appendTypedArgument(major: 5, UInt64(ranges.count), to: &out)
    for range in ranges {
        out.append(contentsOf: keyBytes[range.start..<range.end])
        entries[range.index].node.write(to: &out)
    }
}

// MARK: - Encoder

private final class _CBOREncoder: Encoder {
    let path: EncodingPath
    var codingPath: [any CodingKey] { path.codingPath }
    private let userInfoStorage: [CodingUserInfoKey: Any]?
    var userInfo: [CodingUserInfoKey: Any] { userInfoStorage ?? [:] }

    private var topContainer: (any EncodingContainerNode)?

    init(path: EncodingPath = EncodingPath(), userInfo: [CodingUserInfoKey: Any]?) {
        self.path = path
        self.userInfoStorage = userInfo
    }

    /// This encoder's result as a node (for nesting), or `null` if nothing was encoded.
    var asNode: EncodingNode {
        if let topContainer { return .container(topContainer) }
        return .scalar(.null)
    }

    func write(to out: inout [UInt8]) {
        if let topContainer {
            topContainer.write(to: &out)
        } else {
            out.append(0xf6) // null
        }
    }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        let container = KeyedContainer<Key>(path: path, userInfo: userInfoStorage)
        topContainer = container
        return KeyedEncodingContainer(container)
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer {
        let container = UnkeyedContainer(path: path, userInfo: userInfoStorage)
        topContainer = container
        return container
    }

    func singleValueContainer() -> any SingleValueEncodingContainer {
        let container = SingleValueContainer(path: path, userInfo: userInfoStorage)
        topContainer = container
        return container
    }
}

/// Wraps a sub-encoder so its bytes are written lazily (used for `superEncoder`).
private final class EncoderNode: EncodingContainerNode {
    let encoder: _CBOREncoder
    init(_ encoder: _CBOREncoder) { self.encoder = encoder }
    func write(to out: inout [UInt8]) {
        encoder.write(to: &out)
    }
}

// MARK: - Keyed container

private final class KeyedContainer<Key: CodingKey>: KeyedEncodingContainerProtocol, EncodingContainerNode {
    let path: EncodingPath
    var codingPath: [any CodingKey] { path.codingPath }
    let userInfo: [CodingUserInfoKey: Any]?
    private var storage: [(key: CBOR, node: EncodingNode)] = []

    init(path: EncodingPath, userInfo: [CodingUserInfoKey: Any]?) {
        self.path = path
        self.userInfo = userInfo
    }

    func write(to out: inout [UInt8]) {
        writeMap(storage, to: &out)
    }

    private func append(_ node: EncodingNode, for key: Key) {
        append(node, forName: key.stringValue)
    }

    /// Appends under a literal name, for slots a `Key` cannot represent.
    private func append(_ node: EncodingNode, forName name: String) {
        storage.append((.textString(name), node))
    }

    func encodeNil(forKey key: Key) { append(.scalar(.null), for: key) }
    func encode(_ value: Bool, forKey key: Key) { append(.scalar(.bool(value)), for: key) }
    func encode(_ value: String, forKey key: Key) { append(.scalar(.textString(value)), for: key) }
    func encode(_ value: Double, forKey key: Key) { append(.scalar(.double(value)), for: key) }
    func encode(_ value: Float, forKey key: Key) { append(.scalar(.float(value)), for: key) }
    func encode(_ value: Int, forKey key: Key) { append(.scalar(cborFromSigned(Int64(value))), for: key) }
    func encode(_ value: Int8, forKey key: Key) { append(.scalar(cborFromSigned(Int64(value))), for: key) }
    func encode(_ value: Int16, forKey key: Key) { append(.scalar(cborFromSigned(Int64(value))), for: key) }
    func encode(_ value: Int32, forKey key: Key) { append(.scalar(cborFromSigned(Int64(value))), for: key) }
    func encode(_ value: Int64, forKey key: Key) { append(.scalar(cborFromSigned(value)), for: key) }
    func encode(_ value: UInt, forKey key: Key) { append(.scalar(.unsignedInt(UInt64(value))), for: key) }
    func encode(_ value: UInt8, forKey key: Key) { append(.scalar(.unsignedInt(UInt64(value))), for: key) }
    func encode(_ value: UInt16, forKey key: Key) { append(.scalar(.unsignedInt(UInt64(value))), for: key) }
    func encode(_ value: UInt32, forKey key: Key) { append(.scalar(.unsignedInt(UInt64(value))), for: key) }
    func encode(_ value: UInt64, forKey key: Key) { append(.scalar(.unsignedInt(value)), for: key) }

    func encode<T: Encodable>(_ value: T, forKey key: Key) throws {
        append(try boxNode(value, path: path.appending(key), userInfo: userInfo), for: key)
    }

    func nestedContainer<NestedKey: CodingKey>(
        keyedBy keyType: NestedKey.Type, forKey key: Key
    ) -> KeyedEncodingContainer<NestedKey> {
        let container = KeyedContainer<NestedKey>(path: path.appending(key), userInfo: userInfo)
        append(.container(container), for: key)
        return KeyedEncodingContainer(container)
    }

    func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer {
        let container = UnkeyedContainer(path: path.appending(key), userInfo: userInfo)
        append(.container(container), for: key)
        return container
    }

    func superEncoder() -> any Encoder {
        // Deliberately not `superEncoder(forKey: Key(stringValue: "super")!)`.
        //
        // `Key` is the user's `CodingKeys` enum, and a synthesized one has no
        // `super` case — so `init?(stringValue: "super")` returns nil and the
        // force-unwrap traps. That made `superEncoder()` unusable for the exact
        // thing it exists for: a subclass encoding its superclass's storage.
        //
        // The decoder never had this problem because it reads the `"super"`
        // text key straight out of the map. This writes it the same way.
        let encoder = _CBOREncoder(path: path.appending(EncodingPathKey.superclass), userInfo: userInfo)
        append(.container(EncoderNode(encoder)), forName: "super")
        return encoder
    }

    func superEncoder(forKey key: Key) -> any Encoder {
        let encoder = _CBOREncoder(path: path.appending(key), userInfo: userInfo)
        append(.container(EncoderNode(encoder)), for: key)
        return encoder
    }
}

// MARK: - Unkeyed container

private final class UnkeyedContainer: UnkeyedEncodingContainer, EncodingContainerNode {
    let path: EncodingPath
    var codingPath: [any CodingKey] { path.codingPath }
    let userInfo: [CodingUserInfoKey: Any]?
    private var storage: [EncodingNode] = []

    init(path: EncodingPath, userInfo: [CodingUserInfoKey: Any]?) {
        self.path = path
        self.userInfo = userInfo
    }

    var count: Int { storage.count }

    func write(to out: inout [UInt8]) {
        appendTypedArgument(major: 4, UInt64(storage.count), to: &out)
        for node in storage {
            node.write(to: &out)
        }
    }

    func encodeNil() { storage.append(.scalar(.null)) }
    func encode(_ value: Bool) { storage.append(.scalar(.bool(value))) }
    func encode(_ value: String) { storage.append(.scalar(.textString(value))) }
    func encode(_ value: Double) { storage.append(.scalar(.double(value))) }
    func encode(_ value: Float) { storage.append(.scalar(.float(value))) }
    func encode(_ value: Int) { storage.append(.scalar(cborFromSigned(Int64(value)))) }
    func encode(_ value: Int8) { storage.append(.scalar(cborFromSigned(Int64(value)))) }
    func encode(_ value: Int16) { storage.append(.scalar(cborFromSigned(Int64(value)))) }
    func encode(_ value: Int32) { storage.append(.scalar(cborFromSigned(Int64(value)))) }
    func encode(_ value: Int64) { storage.append(.scalar(cborFromSigned(value))) }
    func encode(_ value: UInt) { storage.append(.scalar(.unsignedInt(UInt64(value)))) }
    func encode(_ value: UInt8) { storage.append(.scalar(.unsignedInt(UInt64(value)))) }
    func encode(_ value: UInt16) { storage.append(.scalar(.unsignedInt(UInt64(value)))) }
    func encode(_ value: UInt32) { storage.append(.scalar(.unsignedInt(UInt64(value)))) }
    func encode(_ value: UInt64) { storage.append(.scalar(.unsignedInt(value))) }

    func encode<T: Encodable>(_ value: T) throws {
        storage.append(try boxNode(value, path: path.appendingIndex(count), userInfo: userInfo))
    }

    func nestedContainer<NestedKey: CodingKey>(
        keyedBy keyType: NestedKey.Type
    ) -> KeyedEncodingContainer<NestedKey> {
        let container = KeyedContainer<NestedKey>(path: path.appendingIndex(count), userInfo: userInfo)
        storage.append(.container(container))
        return KeyedEncodingContainer(container)
    }

    func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer {
        let container = UnkeyedContainer(path: path.appendingIndex(count), userInfo: userInfo)
        storage.append(.container(container))
        return container
    }

    func superEncoder() -> any Encoder {
        let encoder = _CBOREncoder(path: path.appendingIndex(count), userInfo: userInfo)
        storage.append(.container(EncoderNode(encoder)))
        return encoder
    }
}

// MARK: - Single-value container

private final class SingleValueContainer: SingleValueEncodingContainer, EncodingContainerNode {
    let path: EncodingPath
    var codingPath: [any CodingKey] { path.codingPath }
    let userInfo: [CodingUserInfoKey: Any]?
    private var node: EncodingNode = .scalar(.null)

    init(path: EncodingPath, userInfo: [CodingUserInfoKey: Any]?) {
        self.path = path
        self.userInfo = userInfo
    }

    func write(to out: inout [UInt8]) {
        node.write(to: &out)
    }

    func encodeNil() { node = .scalar(.null) }
    func encode(_ value: Bool) { node = .scalar(.bool(value)) }
    func encode(_ value: String) { node = .scalar(.textString(value)) }
    func encode(_ value: Double) { node = .scalar(.double(value)) }
    func encode(_ value: Float) { node = .scalar(.float(value)) }
    func encode(_ value: Int) { node = .scalar(cborFromSigned(Int64(value))) }
    func encode(_ value: Int8) { node = .scalar(cborFromSigned(Int64(value))) }
    func encode(_ value: Int16) { node = .scalar(cborFromSigned(Int64(value))) }
    func encode(_ value: Int32) { node = .scalar(cborFromSigned(Int64(value))) }
    func encode(_ value: Int64) { node = .scalar(cborFromSigned(value)) }
    func encode(_ value: UInt) { node = .scalar(.unsignedInt(UInt64(value))) }
    func encode(_ value: UInt8) { node = .scalar(.unsignedInt(UInt64(value))) }
    func encode(_ value: UInt16) { node = .scalar(.unsignedInt(UInt64(value))) }
    func encode(_ value: UInt32) { node = .scalar(.unsignedInt(UInt64(value))) }
    func encode(_ value: UInt64) { node = .scalar(.unsignedInt(value)) }

    func encode<T: Encodable>(_ value: T) throws {
        node = try boxNode(value, path: path, userInfo: userInfo)
    }
}
#endif // !hasFeature(Embedded)
