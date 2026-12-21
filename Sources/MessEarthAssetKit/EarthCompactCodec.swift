import Compression
import Foundation

/// One finalized stream per page. Never pass a partial stream to a decoder
/// that could mistake a full destination buffer for successful completion.
enum EarthCompactCodec
{
    static func compress(_ page: Data) throws -> Data?
    {
        let size = compression_encode_scratch_buffer_size(COMPRESSION_LZFSE)
        guard size <= 1024 * 1024 else { throw EarthAssetError.capacityExceeded }
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: max(1, size), alignment: 64)
        defer { scratch.deallocate() }
        // A valid EAR1 page is nonempty. A zero result means the stream
        // didn't fit or coding failed. Only publish the verified original.
        var output = Data(count: page.count - 1)
        let count = output.withUnsafeMutableBytes
        { (destination: UnsafeMutableRawBufferPointer) in
            page.withUnsafeBytes
            { (source: UnsafeRawBufferPointer) in
                compression_encode_buffer(
                    destination.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    destination.count,
                    source.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    source.count,
                    scratch,
                    COMPRESSION_LZFSE
                )
            }
        }
        guard count > 0 else { return nil }
        output.count = count
        try validateFrame(output, count: page.count)
        return output
    }

    static func expand(_ bytes: Data, count: Int) throws -> Data
    {
        let size = compression_decode_scratch_buffer_size(COMPRESSION_LZFSE)
        guard !bytes.isEmpty, bytes.count < count, count <= EarthCompactCatalog.maximumPageBytes,
              size <= EarthCompactCatalog.maximumDecoderScratchBytes else { throw EarthAssetError.capacityExceeded }
        try validateFrame(bytes, count: count)
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: max(1, size), alignment: 64)
        defer { scratch.deallocate() }

        // A full buffer can mean truncation. One spare byte disambiguates it.
        var output = Data(count: count + 1)
        let written = output.withUnsafeMutableBytes
        { (destination: UnsafeMutableRawBufferPointer) in
            bytes.withUnsafeBytes
            { (source: UnsafeRawBufferPointer) in
                compression_decode_buffer(
                    destination.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    destination.count,
                    source.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    source.count,
                    scratch,
                    COMPRESSION_LZFSE
                )
            }
        }
        guard written == count else { throw EarthCompactError.invalidStream }
        output.count = count
        return output
    }

    // Compression can consume bytes beyond the end marker. Walk just the
    // block envelopes so a second stream or padding cannot hide there.
    // Layout: https://github.com/lzfse/lzfse/blob/master/src/lzfse_internal.h
    private static func validateFrame(_ bytes: Data, count: Int) throws
    {
        try bytes.withUnsafeBytes
        { (raw: UnsafeRawBufferPointer) in
            var offset = 0
            var remaining = count
            func word(_ delta: Int) -> Int
            {
                Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset + delta, as: UInt32.self)))
            }
            while raw.count - offset >= 4
            {
                try Task.checkCancellation()
                let magic = word(0)
                let available = raw.count - offset
                if magic == 0x24787662 // bvx$
                {
                    guard available == 4, remaining == 0 else { throw EarthCompactError.invalidStream }
                    return
                }
                guard available >= 8 else { throw EarthCompactError.invalidStream }
                let decoded = word(4)
                guard decoded > 0, decoded <= remaining else { throw EarthCompactError.invalidStream }
                let length: Int
                switch magic
                {
                    case 0x2D787662: // bvx-
                        length = 8 + decoded
                    case 0x6E787662: // bvxn
                        guard available >= 12 else { throw EarthCompactError.invalidStream }
                        length = 12 + word(8)
                    case 0x32787662: // bvx2
                        guard available >= 32 else { throw EarthCompactError.invalidStream }
                        let header = word(24)
                        guard (32 ... 752).contains(header) else { throw EarthCompactError.invalidStream }
                        // Two 20-bit lengths start at bit 20 of byte 8 and bit 40 of byte 16.
                        let literals = (word(10) >> 4) & 0xFFFFF
                        let matches = word(21) & 0xFFFFF
                        length = header + literals + matches
                    default: throw EarthCompactError.invalidStream
                }
                guard length <= available else { throw EarthCompactError.invalidStream }
                remaining -= decoded
                offset += length
            }
            throw EarthCompactError.invalidStream
        }
    }
}
