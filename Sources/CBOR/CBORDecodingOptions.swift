/// Options controlling how CBOR is decoded, by ``CBOR/decode(_:options:)-(Span<UInt8>,_)``,
/// ``CBOR/decodeFirst(_:options:)-(Span<UInt8>,_)`` and ``CBORDecoder``.
///
/// Encoding takes no options: its output is stable for the same value. See
/// ``CBOR/encode()``.
public struct CBORDecodingOptions: Sendable {
    /// The maximum nesting depth to decode, inclusive.
    ///
    /// A top-level primitive has depth 0; each nested array, map or tag increases
    /// the depth by one. Decoding throws ``CBORError/maxDepthExceeded(limit:offset:)`` when the
    /// limit would be exceeded. This bounds the depth of the parsed CBOR value.
    /// ``CBORDecoder`` also bounds nested `Decodable` calls separately with
    /// ``CBORDecoder/maximumCodableDepth``.
    /// Defaults to `512`, and to `128` in Embedded Swift, where the call stack is
    /// often a small one that a WebAssembly runtime chose. See ``maximumSupportedDepth``.
    ///
    /// A container inside the keys of more than 16 maps is refused whatever this
    /// says, with the same error. A map compares and hashes its keys recursively,
    /// at a cost per level that no general limit covers.
    ///
    /// Values above ``maximumSupportedDepth`` have no additional effect: decoding
    /// stops at that ceiling regardless. See its documentation for why.
    public var maximumDepth: Int

    /// Throw ``CBORError/duplicateMapKey(offset:)`` if a map contains the same
    /// key more than once. Defaults to `true`.
    ///
    /// RFC 8949 §5.6 says a map with a duplicate key is not valid CBOR, and
    /// decoders disagree about which value such a map means. Rejecting it means
    /// bytes that another decoder reads differently never decode silently. Keys
    /// follow RFC 8949 §5.6.1: text compares by UTF-8 bytes, equal floats of
    /// any width (including signed zero) are duplicates, while `1` and `1.0`
    /// remain distinct. Non-shortest integer encodings compare by value.
    ///
    /// Set this to `false` to accept such maps; the last value for a key then wins.
    public var rejectDuplicateMapKeys: Bool

    /// Create decoding options.
    ///
    /// - Parameters:
    ///   - maximumDepth: The deepest nesting to decode. See ``maximumDepth``.
    ///   - rejectDuplicateMapKeys: Whether a map that repeats a key is an error.
    ///     See ``rejectDuplicateMapKeys``.
    #if hasFeature(Embedded)
    public init(
        maximumDepth: Int = 128,
        rejectDuplicateMapKeys: Bool = true
    ) {
        self.maximumDepth = maximumDepth
        self.rejectDuplicateMapKeys = rejectDuplicateMapKeys
    }
    #else
    public init(
        maximumDepth: Int = 512,
        rejectDuplicateMapKeys: Bool = true
    ) {
        self.maximumDepth = maximumDepth
        self.rejectDuplicateMapKeys = rejectDuplicateMapKeys
    }
    #endif

    /// The deepest nesting this library will decode, whatever ``maximumDepth`` says.
    ///
    /// ``CBOR`` is a recursive value type: an array holds `[CBOR]`, whose elements
    /// hold more. Parsing and encoding walk that structure with explicit heap
    /// stacks, and equality and hashing are iterative — but *releasing* a value is
    /// done by the Swift runtime, which recurses once per level and cannot be
    /// intercepted. A value nested deeply enough therefore decodes successfully
    /// and then overflows the stack when it goes out of scope.
    ///
    /// Measured cost is roughly 280 bytes of stack per level, so the ceiling is
    /// really a function of the caller's stack: about 30,000 levels on an 8 MB
    /// main thread but only about 1,800 on a 512 KB thread — which is what Swift
    /// concurrency's cooperative pool gives you. Since a library cannot know
    /// which it is on, it refuses to build values it may be unable to destroy.
    ///
    /// 1024 leaves the default of 512 usable for the CBOR value model while
    /// staying inside the smaller budget. Deeper input fails with
    /// ``CBORError/maxDepthExceeded(limit:offset:)``. `CBORDecoder` additionally
    /// invokes application `Decodable` code and has its own recursion limit.
    public static let maximumSupportedDepth = 1024

    /// The default options.
    public static let `default` = CBORDecodingOptions()
}
