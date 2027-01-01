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
    /// One pass over a film. Only the looker can read `faces`.
    struct Keys: Decodable, Sendable {
        let faces: Data
        let strip: FilmStrip?
        let sheets: [Data]

        var isSensible: Bool {
            guard let strip else { return sheets.isEmpty && !faces.isEmpty }
            return !faces.isEmpty && strip.isSensible && strip.sheets == sheets.count && sheets.allSatisfy { $0.starts(with: Data("RIFF".utf8)) }
        }
    }
    /// A portrait for `people`: what is known of it, or the picture itself.
    struct Face: Encodable, Sendable { let id: String; let numbers: Data?; let picture: Data? }
    struct People: Decodable, Sendable {
        /// Of every picture that was sent. Nil: no face in it.
        let numbers: [String: Data?]
        /// Seconds from, to. Everybody who could be looked for, found or not.
        let seen: [String: [[Double]]]
        let known: Data

        var isSensible: Bool {
            numbers.values.allSatisfy { $0.map { $0.count == 512 } ?? true } && !known.isEmpty
                && seen.values.allSatisfy { spans in
                    spans.allSatisfy { $0.count == 2 && $0[0].isFinite && $0[1].isFinite && 0 <= $0[0] && $0[0] <= $0[1] } && zip(spans, spans.dropFirst()).allSatisfy { $0[1] < $1[0] }
                }
        }
    }
    /// Who is in one picture, the largest face first.
    struct InPicture: Decodable, Sendable {
        struct Person: Codable, Sendable { let id: String; let box: [Double] }
        let people: [Person]
        let unnamed: Int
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
    /// - Parameter area: the part of its picture without black bars, if that is known.
    func keys(_ file: Seen.File, area: [Double]?) async throws -> Findings.Keys
    func people(faces: Data, cast: [Findings.Face]) async throws -> Findings.People
    /// - Parameter known: of this film, from `people`.
    func look(at picture: Data, known: Data) async throws -> Findings.InPicture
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

    func keys(_ file: Seen.File, area: [Double]?) async throws -> Findings.Keys {
        struct Question: Encodable { let path: String; let size: Int64; let seconds: Double; let area: [Double]? }
        let question = Question(path: file.path, size: file.size, seconds: Double(file.ticks) / 10_000_000, area: area)
        return try JSONDecoder().decode(Findings.Keys.self, from: try await send("keys", try JSONEncoder().encode(question), within: .minutes(60), upTo: 128))
    }

    func people(faces: Data, cast: [Findings.Face]) async throws -> Findings.People {
        struct Question: Encodable { let faces: Data; let cast: [Findings.Face] }
        return try JSONDecoder().decode(Findings.People.self, from: try await send("people", try JSONEncoder().encode(Question(faces: faces, cast: cast)), within: .minutes(15), upTo: 16))
    }

    func look(at picture: Data, known: Data) async throws -> Findings.InPicture {
        struct Question: Encodable { let picture: Data; let known: Data }
        return try JSONDecoder().decode(Findings.InPicture.self, from: try await send("look", try JSONEncoder().encode(Question(picture: picture, known: known)), within: .seconds(3)))
    }

    func goOn() async throws { _ = try await send("go-on", Data(), within: .seconds(5)) }

    func stop() async { _ = try? await send("stop", Data(), within: .seconds(5)) }

    private func send(_ path: String, _ body: Data?, within: TimeAmount, upTo megabytes: Int = 1) async throws -> Data {
        var request = HTTPClientRequest(url: "\(url)/\(path)")
        if let body {
            request.method = .POST
            request.body = .bytes(ByteBuffer(data: body))
        }
        let response = try await client.execute(request, timeout: within)
        let data = Data(buffer: try await response.body.collect(upTo: megabytes * 1024 * 1024))
        guard response.status == .ok else {
            struct Failure: Decodable { let error: String }
            let why = (try? JSONDecoder().decode(Failure.self, from: data))?.error ?? "\(response.status)"
            throw [409, 503].contains(response.status.code) ? LookerError.notNow(why) : LookerError.cannot(why)
        }
        return data
    }
}
