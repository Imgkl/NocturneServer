import AsyncHTTPClient
import Foundation
import NIOCore

/// What the looker found, before it is known what it belongs to. Everything is checked: nothing is better than nonsense.
struct Findings: Sendable {
    struct Poster: Decodable, Sendable { let colours: String; let corner: ClientPictures.Corner }
    struct Backdrop: Decodable, Sendable { let focus: Double; let top: Double }
    struct Logo: Decodable, Sendable { let part: [Double]; let style: ClientPictures.Style }
    struct Wall: Decodable, Sendable { let shade: Double; let style: ClientPictures.Style? }
    struct Film: Decodable, Sendable { let line: Data?; let area: [Double]? }
    struct Pictures: Decodable, Sendable {
        struct Found: Decodable, Sendable { let poster: Poster?; let backdrop: Backdrop?; let logo: Logo?; let wall: Wall? }
        let found: Found
        let failed: [String: String]
    }

    static func isShare(_ value: Double) -> Bool { value.isFinite && (0...1).contains(value) }
    /// Left, top, width, height, with something in it and nothing beyond the edge.
    static func isPart(_ box: [Double]) -> Bool {
        box.count == 4 && box.allSatisfy(isShare) && box[2] > 0 && box[3] > 0 && box[0] + box[2] < 1.000_01 && box[1] + box[3] < 1.000_01
    }
}

enum LookerError: Error, CustomStringConvertible {
    /// Busy, too little memory, or dropped because somebody watches. Nothing is wrong with the picture or the film.
    case notNow(String)
    case cannot(String)

    var description: String { switch self { case .notNow(let why), .cannot(let why): why } }
}

/// The other container, which looks at pictures and films (`looker/`).
protocol Looker: Sendable {
    func can() async throws -> (maker: String, parts: Set<Look.Part>)
    /// `middle`: of whoever stands out in the wide picture, when that is known from a cut-out.
    func pictures(_ want: [Look.Part], _ pictures: [Look.Part: Data], shape: Double, middle: Double?) async throws -> Findings.Pictures
    func film(_ file: Seen.File) async throws -> Findings.Film
    /// The looker drops a film when it doesn't hear this for a few seconds.
    func goOn() async throws
    func stop() async
}

struct HTTPLooker: Looker {
    let url: String
    let client: HTTPClient

    func can() async throws -> (maker: String, parts: Set<Look.Part>) {
        struct Answer: Decodable { let maker: String; let can: [String] }
        let answer = try JSONDecoder().decode(Answer.self, from: try await send("", nil, within: .seconds(10)))
        return (answer.maker, Set(answer.can.compactMap(Look.Part.init)))
    }

    func pictures(_ want: [Look.Part], _ pictures: [Look.Part: Data], shape: Double, middle: Double?) async throws -> Findings.Pictures {
        struct Question: Encodable { let want: [Look.Part]; let shape: Double; let middle: Double?; let poster: Data?; let backdrop: Data?; let logo: Data? }
        let question = Question(want: want, shape: shape, middle: middle, poster: pictures[.poster], backdrop: pictures[.backdrop], logo: pictures[.logo])
        return try JSONDecoder().decode(Findings.Pictures.self, from: try await send("pictures", try JSONEncoder().encode(question), within: .minutes(5)))
    }

    func film(_ file: Seen.File) async throws -> Findings.Film {
        struct Question: Encodable { let path: String; let size: Int64; let seconds: Double }
        let question = Question(path: file.path, size: file.size, seconds: Double(file.ticks) / 10_000_000)
        return try JSONDecoder().decode(Findings.Film.self, from: try await send("film", try JSONEncoder().encode(question), within: .minutes(60)))
    }

    func goOn() async throws { _ = try await send("go-on", Data(), within: .seconds(5)) }

    func stop() async { _ = try? await send("stop", Data(), within: .seconds(5)) }

    private func send(_ path: String, _ body: Data?, within: TimeAmount) async throws -> Data {
        var request = HTTPClientRequest(url: "\(url)/\(path)")
        if let body {
            request.method = .POST
            request.body = .bytes(ByteBuffer(data: body))
        }
        let response = try await client.execute(request, timeout: within)
        let data = Data(buffer: try await response.body.collect(upTo: 1024 * 1024))
        guard response.status == .ok else {
            struct Failure: Decodable { let error: String }
            let why = (try? JSONDecoder().decode(Failure.self, from: data))?.error ?? "\(response.status)"
            throw [409, 503].contains(response.status.code) ? LookerError.notNow(why) : LookerError.cannot(why)
        }
        return data
    }
}
