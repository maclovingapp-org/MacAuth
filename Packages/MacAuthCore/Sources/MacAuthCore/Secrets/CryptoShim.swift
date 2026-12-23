// A single place that chooses the crypto implementation.
//
// macOS: Apple's CryptoKit (system framework, reviewed primitives).
// Linux: swift-crypto, Apple's open-source implementation of the same API,
// used only so the standards vectors can run in Linux containers.

#if canImport(CryptoKit)
@_exported import CryptoKit
#else
@_exported import Crypto
#endif
