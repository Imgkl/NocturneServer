import Foundation
import Logging

final class NocturneConfiguration: @unchecked Sendable {
    // Server Settings
    var host: String = "0.0.0.0"
    var port: Int = 8001

    // Jellyfin Connection
    var jellyfinUrl: String = "http://192.168.0.111:8097"
    var jellyfinApiKey: String = ""
    var jellyfinUserId: String = ""

    // Database
    var databasePath: String = "nocturne.sqlite"

    // BYOK - Bring Your Own Key (Optional)
    var anthropicApiKey: String? = nil
    var omdbApiKey: String? = nil

    // Poster cache (on-disk LRU, proxies Jellyfin images)
    var posterCacheDir: String = "/app/data/cache/posters"
    var posterCacheMaxBytes: Int64 = 1_073_741_824  // 1 GiB

    // Cut-outs of the wide pictures, next to the database. Not a cache: they take long to make.
    var cutoutDir: String = "/app/data/cutouts"

    /// Where the looker is, the container that looks at pictures and films (`looker/`). Without it nothing is looked at.
    var lookerUrl: String? = nil

    /// When whole films are gone through, for who is in them and for their small pictures: "off", "night" or ids.
    var learning = Learning.off
    /// Where that is kept, next to the database.
    var filmFiles: FilmFiles { FilmFiles(folder: URL(fileURLWithPath: (databasePath as NSString).deletingLastPathComponent)) }

    // Jellyfin auto-discovery (UDP broadcast on :7359)
    var jellyfinDiscoveryTimeoutMs: Int = 2000

    init() {
        if let path = ProcessInfo.processInfo.environment["NOCTURNE_DATABASE_PATH"], !path.isEmpty {
            self.databasePath = path
        } else {
            self.databasePath = "/app/data/nocturne.sqlite"
        }
        // Poster cache lives alongside the database so they share volume lifecycle.
        let dbDir = (self.databasePath as NSString).deletingLastPathComponent
        self.posterCacheDir = (dbDir as NSString).appendingPathComponent("cache/posters")
        self.cutoutDir = (dbDir as NSString).appendingPathComponent("cutouts")
        if let url = ProcessInfo.processInfo.environment["NOCTURNE_LOOKER_URL"], !url.isEmpty {
            self.lookerUrl = url.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        self.learning = Learning(ProcessInfo.processInfo.environment["NOCTURNE_LEARN"])
        if let override = ProcessInfo.processInfo.environment["NOCTURNE_POSTER_CACHE_DIR"], !override.isEmpty {
            self.posterCacheDir = override
        }
        if let raw = ProcessInfo.processInfo.environment["NOCTURNE_POSTER_CACHE_MAX_BYTES"],
           let bytes = Int64(raw), bytes > 0 {
            self.posterCacheMaxBytes = bytes
        }
    }
}
