// RingStore: streaming RFC 1952 gzip compression, verification and decompression for backup files.
// Uses Darwin's zlib module on Apple platforms and CZlib (zlib1g-dev) on Linux, streaming in 64 KiB
// chunks so large databases never load whole into memory.
import Foundation
#if canImport(zlib)
import zlib
#elseif canImport(CZlibAndroid)
import CZlibAndroid
#else
import CZlib
#endif

/// Why gzip compression, verification or decompression failed.
enum BackupGzipError: Error, Equatable, Sendable {
    case io(String)
    case corrupt(String)
    case tooLarge(limitBytes: Int64)
    case compressFailed(Int32)
}

enum BackupGzip {
    private static let chunkSize = 64 * 1024
    /// Gzip stream window bits (RFC 1952 wrapper around raw DEFLATE).
    private static let gzipWindowBits: Int32 = MAX_WBITS + 16
    /// Hard cap on decompressed bytes when opening a picked or imported backup (4 GiB).
    static let maxDecompressedBytes: Int64 = 4 * 1024 * 1024 * 1024

    /// True when the file at `path` starts with the two-byte RFC 1952 gzip header (0x1F, 0x8B).
    static func isGzipFile(atPath path: String) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return false }
        defer { try? handle.close() }
        guard let magic = try? handle.read(upToCount: 2), magic.count == 2 else { return false }
        return magic[0] == 0x1F && magic[1] == 0x8B
    }

    /// Compresses `sourcePath` into a new deterministic gzip file at `destinationPath` (zero mtime, no
    /// embedded filename, OS unknown = 255). Removes `destinationPath` if anything fails.
    static func compress(from sourcePath: String, to destinationPath: String) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destinationPath) else {
            throw BackupGzipError.io("destination exists")
        }
        let reader: FileHandle
        do {
            reader = try FileHandle(forReadingFrom: URL(fileURLWithPath: sourcePath))
        } catch {
            throw BackupGzipError.io(String(describing: error))
        }
        defer { try? reader.close() }

        guard fm.createFile(atPath: destinationPath, contents: nil) else {
            throw BackupGzipError.io("cannot create destination")
        }
        let writer: FileHandle
        do {
            writer = try FileHandle(forWritingTo: URL(fileURLWithPath: destinationPath))
        } catch {
            try? fm.removeItem(atPath: destinationPath)
            throw BackupGzipError.io(String(describing: error))
        }

        var succeeded = false
        defer {
            try? writer.close()
            if !succeeded { try? fm.removeItem(atPath: destinationPath) }
        }

        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            gzipWindowBits,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { throw BackupGzipError.compressFailed(initStatus) }
        defer { deflateEnd(&stream) }

        var header = gz_header()
        header.time = 0
        header.os = 255
        let hdrStatus = deflateSetHeader(&stream, &header)
        guard hdrStatus == Z_OK else { throw BackupGzipError.compressFailed(hdrStatus) }

        var outBuffer = [UInt8](repeating: 0, count: chunkSize)
        var finished = false
        while !finished {
            let chunk: Data
            do {
                chunk = try reader.read(upToCount: chunkSize) ?? Data()
            } catch {
                throw BackupGzipError.io(String(describing: error))
            }
            let flush = chunk.isEmpty ? Z_FINISH : Z_NO_FLUSH
            if chunk.isEmpty { finished = true }

            try chunk.withUnsafeBytes { rawIn in
                stream.next_in = rawIn.baseAddress.map { UnsafeMutablePointer<Bytef>(mutating: $0.assumingMemoryBound(to: Bytef.self)) }
                stream.avail_in = uInt(chunk.count)

                repeat {
                    let status: Int32 = outBuffer.withUnsafeMutableBytes { rawOut in
                        stream.next_out = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self)
                        stream.avail_out = uInt(chunkSize)
                        return deflate(&stream, flush)
                    }
                    guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR else {
                        throw BackupGzipError.compressFailed(status)
                    }
                    let produced = chunkSize - Int(stream.avail_out)
                    if produced > 0 {
                        do {
                            try writer.write(contentsOf: outBuffer[0..<produced])
                        } catch {
                            throw BackupGzipError.io(String(describing: error))
                        }
                    }
                    if status == Z_STREAM_END { break }
                } while stream.avail_out == 0
            }
        }
        succeeded = true
    }

    /// Streams and verifies the gzip file at `path` (CRC32, ISIZE, complete stream, no trailing garbage),
    /// returning the SHA-256 lower-case hex of the decompressed bytes. `maxBytes` defaults to `nil` (no
    /// limit) so verifying a backup the app just wrote never stops backups from growing with the history.
    static func verify(gzipAtPath path: String, maxBytes: Int64? = nil) throws -> String {
        var sha = RingSHA256()
        try inflateStream(atPath: path, maxBytes: maxBytes) { bytes in
            sha.update(bytes)
        }
        return PacketHex.encode(sha.finalize()).replacingOccurrences(of: " ", with: "")
    }

    /// Decompresses the gzip file at `sourcePath` into a new file at `destinationPath`. Removes
    /// `destinationPath` on any failure. Defaults to `maxDecompressedBytes` (4 GiB) when opening an
    /// external or imported backup.
    static func decompress(from sourcePath: String, to destinationPath: String,
                           maxBytes: Int64? = maxDecompressedBytes) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destinationPath) else {
            throw BackupGzipError.io("destination exists")
        }
        guard fm.createFile(atPath: destinationPath, contents: nil) else {
            throw BackupGzipError.io("cannot create destination")
        }
        let writer: FileHandle
        do {
            writer = try FileHandle(forWritingTo: URL(fileURLWithPath: destinationPath))
        } catch {
            try? fm.removeItem(atPath: destinationPath)
            throw BackupGzipError.io(String(describing: error))
        }
        var succeeded = false
        defer {
            try? writer.close()
            if !succeeded { try? fm.removeItem(atPath: destinationPath) }
        }

        try inflateStream(atPath: sourcePath, maxBytes: maxBytes) { bytes in
            do {
                try writer.write(contentsOf: bytes)
            } catch {
                throw BackupGzipError.io(String(describing: error))
            }
        }
        succeeded = true
    }

    /// Reads and inflates one or more concatenated RFC 1952 gzip members from `path`, checking that the
    /// stream terminates cleanly at EOF with valid CRC32 and ISIZE trailers and stays within `maxBytes`
    /// when a limit is given.
    private static func inflateStream(atPath path: String, maxBytes: Int64?,
                                      consume: (ArraySlice<UInt8>) throws -> Void) throws {
        let reader: FileHandle
        do {
            reader = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        } catch {
            throw BackupGzipError.io(String(describing: error))
        }
        defer { try? reader.close() }

        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, gzipWindowBits, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { throw BackupGzipError.corrupt("inflateInit2 failed (\(initStatus))") }
        defer { inflateEnd(&stream) }

        var outBuffer = [UInt8](repeating: 0, count: chunkSize)
        var sawMember = false
        var memberEnded = false
        var totalProduced: Int64 = 0

        while true {
            let chunk: Data
            do {
                chunk = try reader.read(upToCount: chunkSize) ?? Data()
            } catch {
                throw BackupGzipError.io(String(describing: error))
            }
            if chunk.isEmpty { break }

            try chunk.withUnsafeBytes { rawIn in
                stream.next_in = rawIn.baseAddress.map { UnsafeMutablePointer<Bytef>(mutating: $0.assumingMemoryBound(to: Bytef.self)) }
                stream.avail_in = uInt(chunk.count)

                while stream.avail_in > 0 {
                    if memberEnded {
                        let resetStatus = inflateReset2(&stream, gzipWindowBits)
                        guard resetStatus == Z_OK else {
                            throw BackupGzipError.corrupt("inflateReset2 failed (\(resetStatus))")
                        }
                        memberEnded = false
                    }
                    let status: Int32 = outBuffer.withUnsafeMutableBytes { rawOut in
                        stream.next_out = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self)
                        stream.avail_out = uInt(chunkSize)
                        return inflate(&stream, Z_NO_FLUSH)
                    }
                    let produced = chunkSize - Int(stream.avail_out)
                    if produced > 0 {
                        totalProduced += Int64(produced)
                        if let limit = maxBytes, totalProduced > limit {
                            throw BackupGzipError.tooLarge(limitBytes: limit)
                        }
                        try consume(outBuffer[0..<produced])
                    }
                    switch status {
                    case Z_OK:
                        break
                    case Z_STREAM_END:
                        sawMember = true
                        memberEnded = true
                    case Z_BUF_ERROR:
                        if stream.avail_in == 0 { break }
                        throw BackupGzipError.corrupt("unexpected buffer stall")
                    default:
                        throw BackupGzipError.corrupt("gzip inflate error (\(status))")
                    }
                }
            }
        }
        guard sawMember && memberEnded else {
            throw BackupGzipError.corrupt("truncated gzip stream")
        }
    }
}
