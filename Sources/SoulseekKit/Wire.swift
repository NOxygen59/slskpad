// The Soulseek wire format: little-endian integers, length-prefixed strings and bytes, zlib.
// See https://nicotine-plus.org/doc/SLSKPROTOCOL.html#packing

import Foundation
import zlib

public enum WireError: Error, Equatable, CustomStringConvertible {
    case truncated
    case tooLarge(Int)
    case corrupt(String)

    public var description: String {
        switch self {
        case .truncated: return "message ended early"
        case .tooLarge(let n): return "message too large (\(n) bytes)"
        case .corrupt(let why): return why
        }
    }
}

/// Builds a message body.
public struct MessageWriter {
    public private(set) var data = Data()

    public init() {}

    public mutating func u8(_ v: UInt8) { data.append(v) }
    public mutating func bool(_ v: Bool) { u8(v ? 1 : 0) }

    public mutating func u32(_ v: UInt32) {
        withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
    }

    public mutating func i32(_ v: Int32) { u32(UInt32(bitPattern: v)) }

    public mutating func u64(_ v: UInt64) {
        withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
    }

    public mutating func bytes(_ v: Data) {
        u32(UInt32(clamping: v.count))
        data.append(v)
    }

    /// Strings go out as UTF-8 (what current clients send and read).
    public mutating func string(_ v: String) { bytes(Data(v.utf8)) }

    public mutating func raw(_ v: Data) { data.append(v) }

    /// A server or peer message: length, uint32 code, body.
    public static func frame(code: UInt32, _ build: (inout MessageWriter) -> Void = { _ in }) -> Data {
        var body = MessageWriter()
        body.u32(code)
        build(&body)
        var out = MessageWriter()
        out.u32(UInt32(body.data.count))
        out.raw(body.data)
        return out.data
    }

    /// A peer init or distributed message: length, uint8 code, body.
    public static func frame8(code: UInt8, _ build: (inout MessageWriter) -> Void = { _ in }) -> Data {
        var body = MessageWriter()
        body.u8(code)
        build(&body)
        var out = MessageWriter()
        out.u32(UInt32(body.data.count))
        out.raw(body.data)
        return out.data
    }
}

/// Reads a message body. Every read checks the remaining length: peers are untrusted.
public struct MessageReader {
    public let data: Data
    public private(set) var offset: Int

    /// Strings and byte arrays longer than this are refused (a hostile length would allocate).
    public static let maxField = 64 << 20

    public init(_ data: Data) {
        // Rebase so that offsets start at zero whatever slice we were given.
        self.data = Data(data)
        self.offset = 0
    }

    public var remaining: Int { data.count - offset }
    public var atEnd: Bool { offset >= data.count }

    private mutating func take(_ n: Int) throws -> Data {
        guard n >= 0, n <= remaining else { throw WireError.truncated }
        let out = data.subdata(in: offset..<(offset + n))
        offset += n
        return out
    }

    public mutating func u8() throws -> UInt8 {
        guard remaining >= 1 else { throw WireError.truncated }
        defer { offset += 1 }
        return data[offset]
    }

    public mutating func bool() throws -> Bool { try u8() != 0 }

    public mutating func u32() throws -> UInt32 {
        let b = try take(4)
        return b.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
    }

    public mutating func i32() throws -> Int32 { Int32(bitPattern: try u32()) }

    public mutating func u16() throws -> UInt16 {
        let b = try take(2)
        return b.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(as: UInt16.self)) }
    }

    public mutating func u64() throws -> UInt64 {
        let b = try take(8)
        return b.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
    }

    public mutating func bytes() throws -> Data {
        let n = Int(try u32())
        guard n <= Self.maxField else { throw WireError.tooLarge(n) }
        return try take(n)
    }

    /// UTF-8, else Latin-1: old clients sent their local code page, and every byte sequence is
    /// valid Latin-1, so a name always reads as something.
    public mutating func string() throws -> String {
        let b = try bytes()
        if let s = String(data: b, encoding: .utf8) { return s }
        return String(data: b, encoding: .isoLatin1) ?? ""
    }

    /// Everything left.
    public mutating func rest() -> Data {
        let out = data.subdata(in: offset..<data.count)
        offset = data.count
        return out
    }
}

/// zlib (RFC 1950) as Soulseek uses it for share lists and search results.
public enum Zlib {
    /// Decompressed data larger than this is refused (a small hostile message could expand hugely).
    public static let maxInflated = 256 << 20

    public static func compress(_ input: Data, level: Int32 = 6) -> Data {
        var stream = z_stream()
        guard deflateInit_(&stream, level, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return Data() }
        defer { deflateEnd(&stream) }
        var output = Data(count: Int(deflateBound(&stream, uLong(input.count))))
        let produced: Int = input.withUnsafeBytes { inPtr in
            output.withUnsafeMutableBytes { outPtr in
                stream.next_in = UnsafeMutablePointer(mutating: inPtr.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = outPtr.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(outPtr.count)
                let status = deflate(&stream, Z_FINISH)
                return status == Z_STREAM_END ? Int(stream.total_out) : -1
            }
        }
        guard produced >= 0 else { return Data() }
        output.count = produced
        return output
    }

    public static func decompress(_ input: Data, limit: Int = maxInflated) throws -> Data {
        guard !input.isEmpty else { return Data() }
        var stream = z_stream()
        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw WireError.corrupt("zlib init failed")
        }
        defer { inflateEnd(&stream) }
        var output = Data()
        let chunk = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: chunk)
        var status: Int32 = Z_OK
        try input.withUnsafeBytes { (inPtr: UnsafeRawBufferPointer) in
            stream.next_in = UnsafeMutablePointer(mutating: inPtr.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            repeat {
                let produced: Int = buffer.withUnsafeMutableBytes { outPtr in
                    stream.next_out = outPtr.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunk)
                    status = inflate(&stream, Z_NO_FLUSH)
                    return chunk - Int(stream.avail_out)
                }
                guard status == Z_OK || status == Z_STREAM_END else {
                    throw WireError.corrupt("zlib data is corrupt")
                }
                output.append(contentsOf: buffer[0..<produced])
                guard output.count <= limit else { throw WireError.tooLarge(output.count) }
                if status == Z_OK && produced == 0 && stream.avail_in == 0 {
                    throw WireError.truncated
                }
            } while status != Z_STREAM_END
        }
        return output
    }
}
