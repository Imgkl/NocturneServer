import AsyncHTTPClient
import Foundation

/// What the looks need of Jellyfin.
protocol LooksSource: Sendable {
    /// Every film, show, season and episode, or only this one.
    func seen(only id: String?) async throws -> [String: Seen]
    func picture(_ part: Look.Part, of id: String) async throws -> Data
    /// Throws when it can't be found out.
    func isAnybodyWatching() async throws -> Bool
}

extension JellyfinService: LooksSource {
    func seen(only id: String?) async throws -> [String: Seen] {
        var query = "Recursive=true&IncludeItemTypes=Movie,Series,Season,Episode&Fields=MediaSources,DateCreated&EnableUserData=false"
        if let id { query += "&Ids=\(id)" }
        let answer = try JSONDecoder().decode(Items<SeenDto>.self, from: try await get("Users/\(userId)/Items?\(query)", within: 120, upTo: 128))
        return Dictionary(answer.Items.compactMap { item in item.seen.map { (item.Id.lowercased().replacingOccurrences(of: "-", with: ""), $0) } }, uniquingKeysWith: { $1 })
    }

    /// The very addresses the app used: the same picture in another size gives other numbers.
    func picture(_ part: Look.Part, of id: String) async throws -> Data {
        let name = switch part {
        case .poster: "Primary?maxWidth=400&quality=90"
        case .backdrop: "Backdrop?maxHeight=1620&quality=90"
        default: "Logo?maxWidth=900"
        }
        return try await get("Items/\(id)/Images/\(name)", within: 60, upTo: 64)
    }

    func isAnybodyWatching() async throws -> Bool {
        struct Session: Decodable { struct Playing: Decodable {}; let NowPlayingItem: Playing? }
        return try JSONDecoder().decode([Session].self, from: try await get("Sessions", within: 5, upTo: 16)).contains { $0.NowPlayingItem != nil }
    }

    private func get(_ path: String, within seconds: Int64, upTo megabytes: Int) async throws -> Data {
        var request = HTTPClientRequest(url: "\(baseURL)/\(path)")
        request.headers.add(name: "Authorization", value: "MediaBrowser Token=\"\(apiKey)\"")
        let response = try await httpClient.execute(request, timeout: .seconds(seconds))
        guard response.status == .ok else { throw JellyfinError.httpError(Int(response.status.code), "Jellyfin said \(response.status)") }
        return Data(buffer: try await response.body.collect(upTo: megabytes * 1024 * 1024))
    }

    private struct Items<T: Decodable>: Decodable { let Items: [T] }
}

/// An item as Jellyfin writes it.
struct SeenDto: Decodable {
    struct Source: Decodable {
        struct Stream: Decodable { let `Type`: String?; let Width: Int?; let Height: Int? }
        let Id: String?
        let Path: String?
        let Size: Int64?
        let RunTimeTicks: Int64?
        let MediaStreams: [Stream]?
    }
    let Id: String
    let `Type`: String
    /// "Virtual" for an episode that is only announced.
    let LocationType: String?
    let ImageTags: [String: String]?
    let BackdropImageTags: [String]?
    let DateCreated: String?
    let MediaSources: [Source]?

    var seen: Seen? {
        guard let kind = Seen.Kind(rawValue: `Type`) else { return nil }
        var file: Seen.File?
        if LocationType != "Virtual", let first = MediaSources?.first, let id = first.Id, let path = first.Path, let size = first.Size, let ticks = first.RunTimeTicks {
            let film = first.MediaStreams?.first { $0.`Type` == "Video" }
            file = Seen.File(source: id, size: size, ticks: ticks, path: path, width: film?.Width, height: film?.Height)
        }
        return Seen(
            kind: kind, poster: ImageTags?["Primary"], backdrop: BackdropImageTags?.first, logo: ImageTags?["Logo"], file: file, added: DateCreated ?? "")
    }
}
