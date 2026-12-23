# swift-cbor

[![CI](https://github.com/brokenhandsio/swift-cbor/actions/workflows/ci.yml/badge.svg)](https://github.com/brokenhandsio/swift-cbor/actions/workflows/ci.yml)
[![](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fbrokenhandsio%2Fswift-cbor%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/brokenhandsio/swift-cbor)
[![](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fbrokenhandsio%2Fswift-cbor%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/brokenhandsio/swift-cbor)

A modern, memory-safe [CBOR](https://www.rfc-editor.org/rfc/rfc8949.html) (Concise
Binary Object Representation, RFC 8949) library for Swift.

- **Memory-safe by construction.** Decoding reads through `Span<UInt8>` using only
  bounds-checked access — the library contains **zero** `unsafe` code and compiles
  under `.strictMemorySafety()`.
- **Complete RFC 8949 support.** Every example in RFC 8949 Appendix A round-trips,
  including tags, indefinite-length items, half/single/double floats, and the full
  ±2⁶⁴ integer range.
- **Stable encoding.** The same representation always encodes to the same bytes:
  shortest-form integers, definite lengths and sorted map keys. Floats keep the
  width they were given, so this does not implement RFC 8949 core deterministic
  encoding for floating-point values.
- **Fast and lean.** Benchmarked against other Swift CBOR libraries, with fewer
  allocations and lower instruction counts across decode and encode.
- **Two ways to use it.** Work with the `CBOR` value model directly, or bridge any
  `Codable` type through `CBOREncoder` / `CBORDecoder`.
- **Optional Foundation.** Foundation is used to bridge `Data` and `Date`; it lives behind
  a package trait you can switch off to build with no Foundation dependency at all.
- **Embedded Swift.** The `CBOR` value model builds for Embedded Swift, including
  WebAssembly, and needs neither Foundation nor the Unicode data tables.
- **`Sendable` throughout**, with a `@nonexhaustive` public API designed to evolve
  without source breaks. Codable `userInfo` values must also be `Sendable`.

## Requirements

- Swift 6.3+
- macOS 13 / iOS 16 / tvOS 16 / watchOS 9 / visionOS 1 / Mac Catalyst 16 (or any
  Linux with a Swift 6.3 toolchain)

## Installation

Add the package to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/brokenhandsio/swift-cbor.git", from: "1.0.0"),
],
```

Then add the `CBOR` product to your target:

```swift
.target(
    name: "MyTarget",
    dependencies: [
        .product(name: "CBOR", package: "swift-cbor"),
    ]
),
```

## Usage

### Decoding

`CBOR.decode` reads a single, complete data item and requires the entire input to
be consumed:

```swift
import CBOR

let value = try CBOR.decode([0x83, 0x01, 0x02, 0x03])
// value == .array([.unsignedInt(1), .unsignedInt(2), .unsignedInt(3)])
print(value) // [1, 2, 3]
```

Values print in CBOR diagnostic notation (RFC 8949 §8), such as
`{1: 2, "at": 1(1363896240), "id": h'01ff'}`, with map keys in their encoded
order so the output is stable.

You can decode from a `[UInt8]`, an `ArraySlice<UInt8>`, or a `Span<UInt8>` directly.

Malformed input throws a `CBORError` that says where the problem is, as a byte
offset into the input:

```swift
do {
    _ = try CBOR.decode([0x82, 0x01, 0x62, 0xff, 0xff])
} catch let error as CBORError {
    print(error)        // Invalid UTF-8 in the text string at offset 2
    print(error.offset) // 2
}
```

### Encoding

```swift
let item: CBOR = ["temperature": 21, "unit": "C"]
let bytes = item.encode()
// Map keys are always sorted (RFC 8949 §4.2.1), so the bytes are stable.
```

### Building and reading values

`CBOR` conforms to the relevant `ExpressibleBy*Literal` protocols, so values read
naturally in source:

```swift
let message: CBOR = [
    "id": 42,
    "tags": ["a", "b"],
    "payload": .byteString([0xde, 0xad, 0xbe, 0xef]),
    "note": nil,          // .null
]
```

Read back with subscripts and typed accessors (each returns `nil` on a mismatch):

```swift
message["id"]?.intValue                          // 42
message["tags"]?[.unsignedInt(0)]?.stringValue   // "a"
message["payload"]?.bytesValue                   // [0xde, 0xad, 0xbe, 0xef]
message["note"]?.isNull                          // true
```

Negative integers follow the CBOR encoding, where `.negativeInt(n)` represents
`-1 - n` (so `-1` is `.negativeInt(0)`). The `intValue` accessor and integer literals
hide this for you:

```swift
let alg: CBOR = -7            // .negativeInt(6)
alg.intValue                  // -7
```

### Codable

Bridge any `Encodable` / `Decodable` type, mirroring `JSONEncoder` / `JSONDecoder`:

```swift
struct Reading: Codable {
    var sensor: String
    var value: Double
    var ok: Bool
}

let bytes = try CBOREncoder().encode(Reading(sensor: "abc", value: 1.5, ok: true))
let reading = try CBORDecoder().decode(Reading.self, from: bytes)
```

Swift structs encode to CBOR maps keyed by their property names, with the keys
sorted. All keyed `Codable` containers write text keys: even `[Int: Value]` writes
keys such as `"1"` as text. Use the `CBOR` value model to write integer-keyed maps.
The decoder accepts integer keys as a fallback when the text key is absent.

`[UInt8]` encodes as a byte string rather than an array of integers. It decodes
from a byte string, and also from an array of integers, which is how plain
`Codable` shapes it. Other collections of bytes, such as `ContiguousArray<UInt8>`,
are still arrays.

`Double` and `Float` also decode from integers, as other encoders write whole
numbers, but only from an integer the type holds exactly: 2⁵³ + 1 throws rather
than decoding as a `Double`. A double too large for `Float` throws rather than
becoming infinity.

With the `FoundationSupport` trait enabled (the default), two Foundation
types get a native CBOR form:

- `Data` encodes as a byte string.
- `Date` encodes as epoch-based date/time (tag 1): seconds since 1970, as an
  integer for a whole second and a double otherwise. Decoding also accepts a bare
  number of seconds, as CWT and similar protocols write timestamps. Text dates
  (tag 0) don't decode as `Date`.

Custom `Encodable` and `Decodable` implementations can read contextual values
from `encoder.userInfo` and `decoder.userInfo`. Pass the context when creating a
coder, or set its `userInfo` property before use:

```swift
let contextKey = CodingUserInfoKey(rawValue: "example.context")!
let encoder = CBOREncoder(userInfo: [contextKey: "request"])
let decoder = CBORDecoder(userInfo: [contextKey: "response"])
```

The context reaches nested values and is not part of the CBOR bytes.

### Decoding an embedded item

When a CBOR item is embedded in a larger buffer, `decodeFirst` returns the value
along with how many bytes it consumed — useful for slicing out whatever follows it:

```swift
let (value, consumed) = try CBOR.decodeFirst(buffer)
let remainder = buffer[consumed...]
```

### Decoding options

```swift
let options = CBORDecodingOptions(
    maximumDepth: 16,             // bound nesting on adversarial input (default 512)
    rejectDuplicateMapKeys: false // accept duplicate map keys, last wins (default true)
)
let value = try CBOR.decode(bytes, options: options)
let reading = try CBORDecoder(options: options).decode(Reading.self, from: bytes)
```

Encoding takes no options: it emits stable bytes for the same CBOR representation.
Float cases retain their width rather than using the shortest width.

`maximumDepth` is bounded by `CBORDecodingOptions.maximumSupportedDepth` (1024).
Raising `maximumDepth` above it has no effect — decoding still stops at the ceiling. That
bound is not a preference, it is the thing that keeps the guarantee in
**[Limits](#limits)** true whatever a caller passes.

`CBORDecoder` also limits active `Decodable.init(from:)` calls to 128 by default.
This bounds recursion through the Codable bridge independently of CBOR nesting.
Set `CBORDecoder(maximumCodableDepth: n)` if your model needs more levels;
the safe value depends on your types, build configuration, and thread stack.

### Tags

Tagged items use `CBORTag`, which comes with the common IANA tags:

```swift
let tagged: CBOR = .tagged(.uri, .textString("https://example.com"))
let custom: CBOR = .tagged(CBORTag(1668546817), .array([1, 2, 3]))
```

## Building without Foundation

Foundation is only linked to bridge `Data` and `Date` in the Codable layer, and it is gated
behind the default-on `FoundationSupport` trait. To build with no Foundation
dependency, disable default traits:

```swift
.package(
    url: "https://github.com/brokenhandsio/swift-cbor.git",
    from: "1.0.0",
    traits: [] // enable no traits, omitting the default FoundationSupport
),
```

or, when building this package directly, from the command line:

```sh
swift build --disable-default-traits
swift test --disable-default-traits
```

With the trait off, the entire value model, the `Span`-based parser, value-model
encode/decode, and the Codable bridge for all non-`Data` types are available with
no Foundation linked. (`Data` properties then encode via standard `Codable` as an
array of integers rather than a byte string. Use `[UInt8]` for byte strings without
Foundation.)

## Embedded Swift

The `CBOR` value model builds for [Embedded Swift](https://docs.swift.org/embedded/documentation/embedded/),
and is tested on WebAssembly, where `Int` has 32 bits:

```sh
swift build --swift-sdk swift-6.4.4-RELEASE_wasm-embedded
```

Embedded Swift has no `Codable`, so `CBOREncoder` and `CBORDecoder` are not
available there. Decode to a `CBOR` value and read it with the subscripts and typed
accessors instead:

```swift
let key = try CBOR.decode(bytes, options: CBORDecodingOptions(maximumDepth: 4))
guard let x = key[-2]?.bytesValue, let y = key[-3]?.bytesValue else { ... }
```

The library itself uses nothing that needs the Unicode data tables, so a program
does not have to link `libswiftUnicodeDataTables.a` on its account. Text keys are
compared by their UTF-8 bytes, as RFC 8949 defines.

`maximumDepth` defaults to 128 in Embedded Swift rather than 512. A decoded value is
released recursively (see **[Limits](#limits)**), and on WebAssembly the call stack
belongs to the runtime rather than to the program. In WasmKit a debug build runs out
of it releasing maps nested about 380 deep, and arrays about 840 deep. Lower
`maximumDepth` further to what your data needs when the input is untrusted.

`EmbeddedTests/` holds the tests for this as a program, since Swift Testing does not
run in Embedded Swift. CI builds it for WebAssembly and runs it in WasmKit:

```sh
swift build --package-path EmbeddedTests -c release --swift-sdk swift-6.4.4-RELEASE_wasm-embedded
```

## Documentation

API documentation is built with [DocC](https://www.swift.org/documentation/docc/).
The DocC plugin is gated behind an environment flag so consumers of the library never
resolve it:

```sh
CBOR_DOCC=1 swift package generate-documentation --target CBOR
```

## Benchmarks

Benchmarks use [ordo-one/benchmark](https://github.com/ordo-one/benchmark) and live
under `Benchmarks/`. They are likewise gated behind an environment flag so the
harness's dependency tree never reaches library consumers — a plain `import CBOR`
resolves with **zero** external dependencies:

```sh
CBOR_BENCHMARK=1 swift package benchmark
```

They cover COSE-key decode/encode, large array/map throughput, full round-trips, and
the Codable bridge.

CI gates on **allocation count**, which is deterministic. The p90 for each benchmark is
pinned in `Thresholds/` and checked by `swift package benchmark thresholds check`; a run
that allocates more fails the build, and so does one that allocates less, so an
improvement is recorded deliberately rather than absorbed silently.

Instruction count is collected locally but **not** on CI — GitHub's containers do not
expose the perf counters it needs, so the metric is simply absent from the Linux run.
Peak resident memory is reported for information and is not gated: it is a whole-process
high-water mark that moves with allocator behaviour and runner image.

## Limits

Like any Swift CBOR library built on a recursive value type, a decoded `CBOR` value is
**deallocated recursively** — freeing a value nested many thousands of levels deep can
exhaust the stack. CBOR parsing and encoding are iterative and never
recurse on input nesting, and `CBORDecodingOptions.maximumDepth` (default 512) bounds
how deep a decoded value can be, so values decoded from untrusted input free safely on ordinary
stacks. Lower `maximumDepth` if you decode on threads with unusually small stacks.

A map's keys are the one place that does recurse: `Dictionary` compares and hashes a
key that holds a map by calling back into the library, at several stack frames per
level. The decoder therefore refuses a container inside the keys of more than 16 maps,
whatever `maximumDepth` says.

`CBORDecoder` calls into Swift's `Decodable` implementations, which can recurse.
Its separate `maximumCodableDepth` limit (default 128) rejects deep recursion
through the Codable bridge before the tested recursive models exhaust ordinary
worker-thread stacks. Custom `Decodable` implementations can still recurse
inside their own code without calling the decoder; this limit cannot bound
that application code.

Raising it does not remove the bound: `maximumSupportedDepth` (1024) is a hard ceiling
the decoder applies regardless. Without it, `maximumDepth` would be a guard a caller
could switch off by accident — the depth at which the runtime's own deallocation
overflows the stack is a property of the platform, not something the caller gets to
choose. Both this and the recursive-hashing overflow beside it were found by fuzzing.

## Fuzzing

The safety claims above are continuously tested rather than asserted. The library is
fuzzed with [swift-fuzz](https://github.com/brokenhandsio/swift-fuzz), which builds
libFuzzer harnesses against the real API:

| Target | Covers |
| --- | --- |
| `CBORDecode` | Decoding arbitrary bytes |
| `CBORRoundTrip` | Decode, re-encode, decode again — asserting a fixed point |
| `CBORDeepNesting` | Nesting depth, with inputs far larger than libFuzzer's default |
| `CBORDeepMapKeys` | Maps with many keys sharing a deeply nested prefix |
| `CBORDecodingOptions` | The options themselves: depth limit and duplicate-key rejection |
| `CBORDecodeFirst` | That `decodeFirst` never reports consuming more bytes than it was given |
| `CBORCodable` | The `Codable` bridge, asserting a stable encode fixed point |

Four bugs have been found this way and all four are fixed: float identity on map keys
(`NaN != NaN` broke maps with NaN keys), recursive hashing overflowing the stack,
recursive deallocation — bounded rather than fixed, which is what `maximumSupportedDepth`
is for — and a force-unwrap in `superEncoder()`.

CI fuzzes in two ways. A **replay** gate on every push and pull request builds each
target on Swift 6.3 and 6.4 and re-runs the committed corpus and every saved crash
artefact, so a previously-fixed bug cannot come back unnoticed. A nightly **soak** fuzzes
each target for ten minutes and uploads anything it finds. Corpora and crash artefacts live in `Fuzzing/` and are committed deliberately:
they are the regression suite.

```sh
cd Fuzzing
swift package --allow-writing-to-package-directory fuzz CBORDecode --time 60
```

## License

swift-cbor is available under the MIT license. See [LICENSE](LICENSE) for details.
