# ``CBOR``

A modern, memory-safe CBOR (Concise Binary Object Representation, RFC 8949) library
for Swift.

## Overview

swift-cbor decodes and encodes CBOR through a simple value model, ``CBOR``, and also
bridges any `Codable` type via ``CBOREncoder`` and ``CBORDecoder``.

Decoding reads through `Span<UInt8>` using only bounds-checked access, so the library
contains no `unsafe` code and builds under strict memory safety. Encoding is stable
for the same representation: shortest-form integers, definite lengths and sorted
map keys. Floats keep the width they were given, so the library does not implement
RFC 8949 core deterministic encoding for floating-point values.

```swift
import CBOR

// Value model
let value = try CBOR.decode([0x83, 0x01, 0x02, 0x03]) // .array([1, 2, 3])
let bytes = value.encode()

// Codable bridge
struct Reading: Codable { var sensor: String; var value: Double }
let encoded = try CBOREncoder().encode(Reading(sensor: "abc", value: 1.5))
let reading = try CBORDecoder().decode(Reading.self, from: encoded)
```

Embedded Swift has no `Codable`, so only the value model is available there.

## Topics

### The value model

- ``CBOR``
- ``CBORTag``
- ``CBORSimpleValue``

### Decoding and encoding

- ``CBOREncoder``
- ``CBORDecoder``
- ``CBORDecodingOptions``

### Errors

- ``CBORError``
