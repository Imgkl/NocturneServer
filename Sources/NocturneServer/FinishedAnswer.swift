import CZlib
import Crypto
import Foundation
import Hummingbird

/// An answer an app keeps, ready to be sent: the bytes, the same packed, and the tag that names them.
struct FinishedAnswer: Sendable {
    let tag: String
    let plain: ByteBuffer
    /// Nil when it wasn't asked for or didn't work. Then everybody gets the plain bytes.
    let gzipped: ByteBuffer?

    /// - Parameter last: what was sent until now. It is kept when nothing in it changed.
    init(_ value: some Encodable, packed: Bool = false, last: FinishedAnswer? = nil) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        let tag = "\"\(SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined())\""
        if let last, last.tag == tag {
            self = last
            return
        }
        self.tag = tag
        plain = ByteBuffer(bytes: data)
        gzipped = packed ? data.gzipped().map { ByteBuffer(bytes: $0) } : nil
    }

    /// All of it, or just "nothing changed" to an app that already has it.
    func response(knownTag: String?, accepted: String? = nil) -> Response {
        var headers: HTTPFields = [.eTag: tag, .cacheControl: "no-cache"]
        if gzipped != nil { headers[.vary] = "Accept-Encoding" }
        if let knownTag, knownTag.split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "W/", with: "") == tag }) {
            return Response(status: .notModified, headers: headers)
        }
        headers[.contentType] = "application/json; charset=utf-8"
        guard let gzipped, Self.takesGzip(accepted) else { return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: plain)) }
        headers[.contentEncoding] = "gzip"
        return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: gzipped))
    }

    func response(to request: Request) -> Response { response(knownTag: request.headers[.ifNoneMatch], accepted: request.headers[.acceptEncoding]) }

    /// Reads `Accept-Encoding`, for example "gzip, deflate, br" or "gzip;q=0, *".
    static func takesGzip(_ accepted: String?) -> Bool {
        var any = false
        for part in (accepted ?? "").lowercased().split(separator: ",") {
            let words = part.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            let weight = words.dropFirst().first { $0.hasPrefix("q=") }.map { Double($0.dropFirst(2)) ?? 0 } ?? 1
            if words.first == "gzip" { return weight > 0 }
            if words.first == "*" { any = weight > 0 }
        }
        return any
    }
}

extension Data {
    func gzipped(level: Int32 = 6) -> Data? {
        var stream = z_stream()
        guard gzip_start(&stream, level) == Z_OK else { return nil }
        defer { deflateEnd(&stream) }
        var out = Data(count: Int(deflateBound(&stream, UInt(count))))
        let size = out.count
        let done = withUnsafeBytes { from in
            out.withUnsafeMutableBytes { to in
                // zlib only reads from here, even though its header doesn't promise that.
                stream.next_in = UnsafeMutablePointer(mutating: from.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(from.count)
                stream.next_out = to.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(size)
                return deflate(&stream, Z_FINISH)
            }
        }
        guard done == Z_STREAM_END else { return nil }
        return out.prefix(Int(stream.total_out))
    }
}
