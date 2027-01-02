import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdFluent
import Logging

/// `POST clients/people/{id}/look`: who is in the very picture somebody has on their screen.
///
/// The only address here that takes a picture from outside. So it asks who wants something before it reads anything,
/// never opens the picture itself, and keeps nothing of it.
struct LookAt: Sendable {
    /// A refusal. `stop`: the rest of what is being sent isn't taken any more.
    private struct No: Error { let status: HTTPResponse.Status; let why: String; var again: Int? = nil; var stop = false }
    private struct Answer: Encodable { let at: Double; let people: [Findings.InPicture.Person]; let unnamed: Int }

    static let most = 500 * 1024, longest = 1280
    let fluent: Fluent
    let source: @Sendable () -> any LooksSource
    let looker: (any Looker)?
    var patience: Duration = .seconds(2)
    let limits = LookLimits()
    private let logger = Logger(label: "People")

    init(fluent: Fluent, source: @escaping @Sendable () -> any LooksSource, looker: (any Looker)?) {
        self.fluent = fluent
        self.source = source
        self.looker = looker
    }

    /// - Parameter stopReading: takes nothing more from whoever is asking.
    func response(_ id: String, _ request: Request, from address: String?, stopReading: () -> Void) async throws -> Response {
        var response: Response
        do {
            response = try jsonResponse(try await answer(id, request, from: address))
        } catch let no as No {
            if no.stop { stopReading() }
            response = try jsonResponse(ErrorResponse(error: "HTTP Error", message: no.why, status: no.status.code), status: no.status)
            if let again = no.again { response.headers[.retryAfter] = "\(again)" }
        }
        response.headers[.cacheControl] = "no-store"
        return response
    }

    private func answer(_ id: String, _ request: Request, from address: String?) async throws -> Answer {
        guard let address, LookLimits.isPrivate(address) else { throw No(status: .forbidden, why: "Only from the same network", stop: true) }
        // A browser says so by itself and can't be kept from it. This is for apps.
        guard request.headers[.origin] == nil, request.headers[.secFetchSite] == nil else { throw No(status: .forbidden, why: "Not for web pages", stop: true) }
        guard request.headers[.contentType]?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() == "image/jpeg" else {
            throw No(status: .unsupportedMediaType, why: "Only a JPEG", stop: true)
        }
        guard let at = request.uri.queryParameters["at"].flatMap({ Double($0) }), at.isFinite, at >= 0 else { throw No(status: .badRequest, why: "at: seconds", stop: true) }
        let length = request.headers[.contentLength].flatMap { Int($0) } ?? Self.most
        guard length <= Self.most else { throw No(status: .contentTooLarge, why: "At most 500 KB", stop: true) }
        if let wait = await limits.admit(address, bytes: length) { throw No(status: .tooManyRequests, why: "Too often", again: wait) }

        guard let tag = request.uri.queryParameters["tag"], let look = try await ClientPictures.look(id, .people, on: fluent.db()), let people = look.line,
            let known = look.known, ClientPictures.tag(people) == tag
        else { throw No(status: .notFound, why: "No such people") }
        guard try await isOpen(id) else { throw No(status: .forbidden, why: "This film isn't open") }

        let picture = try await read(request.body)
        guard let size = JPEG.size(picture) else { throw No(status: .unsupportedMediaType, why: "Only a plain JPEG") }
        guard max(size.width, size.height) <= Self.longest else { throw No(status: .contentTooLarge, why: "At most \(Self.longest) dots wide and high") }

        guard let looker else { throw No(status: .serviceUnavailable, why: "Nobody is there to look", again: 60) }
        let began = ContinuousClock.now
        guard await limits.enter() else { throw No(status: .tooManyRequests, why: "Busy", again: 1) }
        let found: Result<Findings.InPicture, any Error>
        do { found = .success(try await looker.look(at: picture, known: known)) } catch { found = .failure(error) }
        await limits.leave()
        do {
            let found = try found.get()
            let cast = Set(try JSONDecoder().decode(FilmPeople.self, from: people).people.map(\.id))
            guard found.unnamed >= 0, found.people.allSatisfy({ cast.contains($0.id) && Findings.isPart($0.box) }) else { throw LookerError.notNow("no sensible answer") }
            logger.info("\(found.people.count) names in \(Int(began.duration(to: .now) / .milliseconds(1))) ms")
            return Answer(at: at, people: found.people, unnamed: found.unnamed)
        } catch LookerError.cannot {
            throw No(status: .unsupportedMediaType, why: "This JPEG can't be read")
        } catch {
            logger.warning("nobody looked: \(error)")
            throw No(status: .serviceUnavailable, why: "Not now", again: 2)
        }
    }

    private func isOpen(_ id: String) async throws -> Bool {
        if await limits.wasOpen(id) { return true }
        guard let opened = try? await source().opened() else { throw No(status: .serviceUnavailable, why: "Jellyfin doesn't answer", again: 5) }
        guard opened.all.contains(id) else { return false }
        await limits.isOpen(id)
        return true
    }

    /// Takes no more than it may, whatever was announced, and doesn't wait for ever.
    private func read(_ body: RequestBody) async throws -> Data {
        let patience = patience
        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                var data = Data()
                for try await part in body {
                    guard data.count + part.readableBytes <= Self.most else { throw No(status: .contentTooLarge, why: "At most 500 KB", stop: true) }
                    data.append(contentsOf: part.readableBytesView)
                }
                return data
            }
            group.addTask {
                try await Task.sleep(for: patience)
                throw No(status: .requestTimeout, why: "The picture took too long", stop: true)
            }
            defer { group.cancelAll() }
            return try await group.next() ?? Data()
        }
    }
}

extension HTTPField.Name {
    static let secFetchSite = Self("Sec-Fetch-Site")!
}

/// How often somebody may ask who is in a picture, and whose turn it is.
actor LookLimits {
    /// Fills up again by itself, up to `most`.
    private struct Bucket {
        let most: Double, perSecond: Double
        var left: Double, at: ContinuousClock.Instant

        init(_ most: Double, perSecond: Double, at now: ContinuousClock.Instant) { (self.most, self.perSecond, left, at) = (most, perSecond, most, now) }

        /// Seconds until there is enough, 0 when there is.
        mutating func wait(for amount: Double, at now: ContinuousClock.Instant) -> Double {
            left = min(most, left + max(0, at.duration(to: now) / .seconds(1)) * perSecond)
            at = now
            return left >= amount ? 0 : (amount - left) / perSecond
        }
    }

    /// What an address may still send, and what it sent within the last minute.
    private struct Guest { var pictures: Bucket; var sent: [(at: ContinuousClock.Instant, bytes: Int)] = [] }

    private static let inAMinute = 20_000_000
    private var guests: [String: Guest] = [:], all: Bucket
    private var open: (id: String, until: ContinuousClock.Instant)?
    private var isBusy = false, waiting: CheckedContinuation<Void, Never>?

    init() { all = Bucket(4, perSecond: 2, at: .now) }

    /// One picture a second, three at once at the start, 20 MB in a minute, and two a second from everybody together.
    /// - Returns: nil when it may come in, or after how many seconds to ask again.
    func admit(_ address: String, bytes size: Int, at now: ContinuousClock.Instant = .now) -> Int? {
        // Whoever was away for a minute begins anew anyway.
        if guests.count > 200 { guests = guests.filter { $0.value.pictures.at.duration(to: now) < .seconds(60) } }
        guard guests[address] != nil || guests.count < 1000 else { return 60 }
        var guest = guests[address] ?? Guest(pictures: Bucket(3, perSecond: 1, at: now))
        guest.sent.removeAll { $0.at.duration(to: now) >= .seconds(60) }
        var wait = max(guest.pictures.wait(for: 1, at: now), all.wait(for: 1, at: now)), much = guest.sent.reduce(size) { $0 + $1.bytes } - Self.inAMinute
        for old in guest.sent where much > 0 {
            much -= old.bytes
            wait = max(wait, 60 - old.at.duration(to: now) / .seconds(1))
        }
        if much > 0 { wait = 60 }
        if wait <= 0 {
            (guest.pictures.left, all.left) = (guest.pictures.left - 1, all.left - 1)
            guest.sent.append((now, size))
        }
        guests[address] = guest
        return wait <= 0 ? nil : Int(wait.rounded(.up))
    }

    /// Jellyfin isn't asked again for every picture.
    func isOpen(_ id: String, at now: ContinuousClock.Instant = .now) { open = (id, now + .seconds(5)) }
    func wasOpen(_ id: String, at now: ContinuousClock.Instant = .now) -> Bool { open.map { $0.id == id && now < $0.until } ?? false }

    /// One picture is looked at and one may wait. False for a third.
    func enter() async -> Bool {
        guard isBusy else {
            isBusy = true
            return true
        }
        guard waiting == nil else { return false }
        await withCheckedContinuation { waiting = $0 }
        return true
    }

    var isSomebodyWaiting: Bool { waiting != nil }

    func leave() {
        guard let next = waiting else { return isBusy = false }
        waiting = nil
        next.resume()
    }

    /// An address of somebody at home, or in the same Tailscale network.
    static func isPrivate(_ address: String) -> Bool {
        var four = in_addr(), six = in6_addr()
        if inet_pton(AF_INET, address, &four) == 1 { return isPrivate(withUnsafeBytes(of: four) { Array($0) }) }
        guard inet_pton(AF_INET6, String(address.prefix { $0 != "%" }), &six) == 1 else { return false }
        let bytes = withUnsafeBytes(of: six) { Array($0) }
        if bytes.prefix(12) == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF] { return isPrivate(Array(bytes.suffix(4))) }
        return bytes[0] & 0xFE == 0xFC || (bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80) || bytes == Array(repeating: 0, count: 15) + [1]
    }

    private static func isPrivate(_ four: [UInt8]) -> Bool {
        switch (four[0], four[1]) {
        case (10, _), (127, _), (192, 168), (169, 254), (172, 16...31), (100, 64...127): true
        default: false
        }
    }
}

enum JPEG {
    /// What a plain JPEG says about its size, from the first bytes. Nil for anything else.
    ///
    /// Progressive ones are anything else, too: they can be made so that unpacking a small one takes minutes.
    static func size(_ data: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](data)
        guard bytes.starts(with: [0xFF, 0xD8]) else { return nil }
        var at = 2
        while at + 9 < bytes.count {
            guard bytes[at] == 0xFF else { return nil }
            let kind = bytes[at + 1], length = Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
            switch kind {
            case 0xFF: at += 1
            case 0xC0, 0xC1:
                let height = Int(bytes[at + 5]) << 8 | Int(bytes[at + 6]), width = Int(bytes[at + 7]) << 8 | Int(bytes[at + 8])
                return bytes[at + 4] == 8 && width > 0 && height > 0 ? (width, height) : nil
            // Tables, notes and pictures of other programs come before.
            case 0xC4, 0xDB, 0xDD, 0xE0...0xEF, 0xFE:
                guard length >= 2 else { return nil }
                at += 2 + length
            default: return nil
            }
        }
        return nil
    }
}
