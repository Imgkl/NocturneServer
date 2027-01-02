import AsyncHTTPClient
import FluentKit
import Foundation
import HTTPTypes
import Hummingbird
import Logging
import NIOCore

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

final class APIRoutes: @unchecked Sendable {
  let movieService: MovieService
  let config: NocturneConfiguration
  let logger = Logger(label: "APIRoutes")
  let httpClient: HTTPClient
  let outbound: OutboundClient
  let enrichmentRoutes: EnrichmentRoutes
  let modelSettingsRoutes: ModelSettingsRoutes
  let notesRoutes: NotesRoutes
  let moodRoutes: MoodRoutes
  let readyAnswers: ReadyAnswers
  let lookAt: LookAt
  let looksJob: LooksJob?
  let posterCache: PosterCache?

  init(
    movieService: MovieService,
    config: NocturneConfiguration,
    httpClient: HTTPClient,
    outbound: OutboundClient,
    enrichmentRoutes: EnrichmentRoutes,
    modelSettingsRoutes: ModelSettingsRoutes,
    notesRoutes: NotesRoutes,
    moodRoutes: MoodRoutes,
    readyAnswers: ReadyAnswers,
    lookAt: LookAt,
    looksJob: LooksJob?
  ) {
    self.movieService = movieService
    self.config = config
    self.httpClient = httpClient
    self.outbound = outbound
    self.enrichmentRoutes = enrichmentRoutes
    self.modelSettingsRoutes = modelSettingsRoutes
    self.notesRoutes = notesRoutes
    self.moodRoutes = moodRoutes
    self.readyAnswers = readyAnswers
    self.lookAt = lookAt
    self.looksJob = looksJob
    self.posterCache = (try? PosterCache(
      dir: config.posterCacheDir,
      maxBytes: config.posterCacheMaxBytes
    ))
    if self.posterCache == nil {
      logger.warning("PosterCache init failed; poster endpoint will proxy without caching")
    }
  }

  private static let version = ProcessInfo.processInfo.environment["NOCTURNE_VERSION"] ?? "dev"

  func addRoutes(to router: Router<ServerContext>) {
    // Health check
    router.get("/health") { _, _ in Response(status: .ok) }
    // Version endpoint
    router.get("/version") { _, _ in
      struct VersionResponse: Codable { let version: String }
      return try jsonResponse(VersionResponse(version: Self.version))
    }

    let api = router.group("api/v1")

    addMovieRoutes(to: api)
    addSyncRoutes(to: api)
    addSettingsRoutes(to: api)
    addClientRoutes(to: api)
    addAdminRoutes(to: api)
    addJellyfinDiscoveryRoutes(to: api)
    addOnboardingRoutes(to: api)
    enrichmentRoutes.addRoutes(to: api)
    modelSettingsRoutes.addRoutes(to: api)
    notesRoutes.addRoutes(to: api)
    moodRoutes.addRoutes(to: api)
  }

  // MARK: - Movie Routes (posters)

  private func addMovieRoutes(to router: RouterGroup<ServerContext>) {
    let movies = router.group("movies")

    // Poster proxy: fetches from Jellyfin on cache miss, serves from disk on hit.
    // Sizes: thumb=200w, medium=400w, full=original.
    movies.get(":id/poster") { request, context -> Response in
      let jellyfinId = String(try context.parameters.require("id"))
      let size = request.uri.queryParameters["size"].map { String($0) } ?? "medium"
      let fillWidth: Int?
      switch size {
      case "thumb":  fillWidth = 200
      case "full":   fillWidth = nil
      default:       fillWidth = 400  // "medium" and unknown
      }
      let cacheKey = "\(jellyfinId)-\(size)"

      // Cache hit
      if let entry = self.posterCache?.get(key: cacheKey) {
        return Self.imageResponse(
          data: entry.data,
          contentType: entry.contentType,
          cacheHit: true
        )
      }

      // Miss — fetch from Jellyfin
      let (data, contentType): (Data, String)
      do {
        (data, contentType) = try await self.movieService.jellyfinService
          .fetchPosterBytes(itemId: jellyfinId, fillWidth: fillWidth)
      } catch {
        self.logger.info("Poster fetch failed for \(jellyfinId) size=\(size): \(error)")
        throw HTTPError(.notFound)
      }

      self.posterCache?.set(key: cacheKey, data: data, contentType: contentType)
      return Self.imageResponse(data: data, contentType: contentType, cacheHit: false)
    }
  }

  private static func imageResponse(data: Data, contentType: String, cacheHit: Bool) -> Response {
    let body = responseBody(from: data)
    let headers = HTTPFields([
      HTTPField(name: .contentType, value: contentType),
      HTTPField(name: .cacheControl, value: "public, max-age=604800, immutable"),
      HTTPField(name: HTTPField.Name("X-Nocturne-Cache")!, value: cacheHit ? "hit" : "miss"),
    ])
    return Response(status: .ok, headers: headers, body: body)
  }

  // MARK: - Sync Routes

  private func addSyncRoutes(to router: RouterGroup<ServerContext>) {
    let sync = router.group("sync")

    sync.post("jellyfin") { request, context in
      let store = SettingsStore(db: self.movieService.fluent.db(), logger: self.logger)
      try await store.ensureTable()
      if let url = try await store.get("jellyfin_url"),
        let api = try await store.get("jellyfin_api_key"),
        let uid = try await store.get("jellyfin_user_id")
      {
        self.movieService.reconfigureJellyfin(baseURL: url, apiKey: api, userId: uid)
      }
      let fullSync = request.uri.queryParameters["full"].map { String($0) == "true" } ?? false
      return try jsonResponse(try await self.movieService.syncWithJellyfin(fullSync: fullSync))
    }

    sync.get("status") { request, context in
      return try jsonResponse(try await self.movieService.getSyncStatus())
    }

    sync.post("test-connection") { request, context in
      return try jsonResponse(try await self.movieService.testJellyfinConnection())
    }
  }

  // MARK: - Jellyfin Discovery (UDP broadcast on :7359)

  private func addJellyfinDiscoveryRoutes(to router: RouterGroup<ServerContext>) {
    let jellyfin = router.group("jellyfin")
    struct DiscoveryResponse: Codable { let servers: [JellyfinDiscovery.Server] }

    jellyfin.post("discover") { request, context in
      let timeout = self.config.jellyfinDiscoveryTimeoutMs
      do {
        let servers = try await JellyfinDiscovery.discover(timeoutMs: timeout)
        return try jsonResponse(DiscoveryResponse(servers: servers))
      } catch {
        self.logger.warning("Jellyfin discovery failed: \(error)")
        return try jsonResponse(DiscoveryResponse(servers: []))
      }
    }
  }

  // MARK: - Clients Routes (ID-only surface for mobile/desktop clients)
  private func addClientRoutes(to router: RouterGroup<ServerContext>) {
    let clients = router.group("clients")

    clients.get("ping") { request, context in
      return try jsonResponse(SuccessResponse(success: true))
    }

    // What an app needs of the moods: the list, the films of one, and the moods of films it knows.
    struct ClientMood: Codable {
      let title: String
      let description: String
    }
    struct ClientMoods: Codable { let moods: [String: ClientMood] }
    clients.get("moods") { _, _ in
      let moods = try await self.moodRoutes.job.moods()
      return try jsonResponse(ClientMoods(moods: Dictionary(uniqueKeysWithValues: moods.map { ($0.slug, ClientMood(title: $0.title, description: $0.ask)) })))
    }

    // All of it at once, for an app to keep. Asked again with the last ETag, an unchanged library answers 304 with nothing in it.
    clients.get("library") { request, _ in
      try await self.readyAnswers.library.current().response(to: request)
    }

    // Who stands out in a film's wide picture. The address, with its tag, comes from the library.
    let cutouts = CutoutFiles(folder: URL(fileURLWithPath: config.cutoutDir))
    clients.get("cutouts/:id") { request, context in
      try await cutouts.response(
        try context.parameters.require("id"), tag: request.uri.queryParameters["tag"].map { String($0) }, on: self.movieService.fluent.db())
    }

    // Everything that has to be worked out about pictures and films. Beside the library, so that nothing there changes.
    clients.get("pictures") { request, _ in
      try await self.readyAnswers.pictures.current().response(to: request)
    }
    clients.get("lines/:id") { request, context in
      try await ClientPictures.line(
        try context.parameters.require("id"), tag: request.uri.queryParameters["tag"].map { String($0) }, on: self.movieService.fluent.db())
    }

    // Who is in a film and when, who is in the picture on somebody's screen, and small pictures to move through a film with.
    let files = config.filmFiles
    clients.get("people/:id") { request, context in
      try await ClientPictures.people(
        try context.parameters.require("id"), tag: request.uri.queryParameters["tag"].map { String($0) }, on: self.movieService.fluent.db())
    }
    clients.post("people/:id/look") { request, context in
      try await self.lookAt.response(try context.parameters.require("id"), request, from: context.remoteAddress?.ipAddress, stopReading: context.stopReading)
    }
    clients.get("strips/:id") { request, context in
      try await ClientPictures.strip(
        try context.parameters.require("id"), tag: request.uri.queryParameters["tag"].map { String($0) }, files: files, on: self.movieService.fluent.db())
    }
    clients.get("strips/:id/:sheet") { request, context in
      try await ClientPictures.strip(
        try context.parameters.require("id"), tag: request.uri.queryParameters["tag"].map { String($0) }, sheet: Int(try context.parameters.require("sheet")) ?? -1,
        files: files, on: self.movieService.fluent.db())
    }

    clients.get("moods/:slug/movies") { _, context in
      let slug = try context.parameters.require("slug")
      let films = try await self.moodRoutes.snapshot().mood(slug).films
      return try jsonResponse(ClientMoodMoviesResponse(slug: slug, jellyfinIds: films.map(\.id)))
    }

    clients.get("tags") { _, _ in
      let snapshot = try await self.moodRoutes.snapshot()
      return try jsonResponse(ClientTagsListResponse(items: snapshot.library.keys.sorted().map(snapshot.clientEntry)))
    }

    // POST /api/v1/clients/tags/batch: moods for a caller-supplied set of Jellyfin IDs.
    // Preserves input order; drops unknown IDs. Capped at 500 per call.
    struct BatchTagsRequest: Codable { let jellyfinIds: [String] }
    clients.post("tags/batch") { request, context in
      let payload = try await request.decode(as: BatchTagsRequest.self, context: context)
      guard payload.jellyfinIds.count <= 500 else { throw HTTPError(.badRequest) }
      let snapshot = try await self.moodRoutes.snapshot()
      return try jsonResponse(ClientTagsListResponse(items: payload.jellyfinIds.filter { snapshot.library[$0] != nil }.map(snapshot.clientEntry)))
    }

    clients.get("movies/:id/tags") { _, context in
      let id = try context.parameters.require("id"), snapshot = try await self.moodRoutes.snapshot()
      guard snapshot.library[id] != nil else { throw HTTPError(.notFound) }
      return try jsonResponse(snapshot.clientEntry(id))
    }

    // OMDb ratings proxy — keeps the key off clients and shares a 15-day cache
    struct OmdbRatingsResponse: Codable { let ratings: [OmdbRating] }

    clients.get("omdb/ratings") { request, context in
      let imdbId =
        request.uri.queryParameters["imdbId"].map { String($0) }?.trimmingCharacters(
          in: .whitespacesAndNewlines) ?? ""

      guard !imdbId.isEmpty else { return try jsonResponse(OmdbRatingsResponse(ratings: [])) }

      let store = SettingsStore(db: self.movieService.fluent.db(), logger: self.logger)
      try await store.ensureTable()
      let savedKey = try await store.get("omdb_api_key") ?? (self.config.omdbApiKey ?? "")
      guard !savedKey.isEmpty else { return try jsonResponse(OmdbRatingsResponse(ratings: [])) }

      let cache = OmdbCacheStore(db: self.movieService.fluent.db(), logger: self.logger)
      try await cache.ensureTable()
      if let cached = try await cache.get(imdbId: imdbId) {
        let fifteenDays: TimeInterval = 15 * 24 * 60 * 60
        if Date().timeIntervalSince(cached.fetchedAt) < fifteenDays {
          return try jsonResponse(OmdbRatingsResponse(ratings: cached.ratings))
        }
      }

      do {
        // Through OutboundClient so the call is metered like every other provider; the
        // awards string is stored alongside the ratings for the enrichment text block.
        guard let payload = try await OmdbClient(outbound: self.outbound).fetch(imdbId: imdbId, apiKey: savedKey) else {
          return try jsonResponse(OmdbRatingsResponse(ratings: []))
        }
        try await cache.set(imdbId: imdbId, ratings: payload.ratings, awards: payload.awards)
        return try jsonResponse(OmdbRatingsResponse(ratings: payload.ratings))
      } catch {
        self.logger.warning("OMDb fetch failed: \(String(describing: error))")
        return try jsonResponse(OmdbRatingsResponse(ratings: []))
      }
    }
  }

  // MARK: - Admin Routes
  private func addAdminRoutes(to router: RouterGroup<ServerContext>) {
    let admin = router.group("admin")

    // What is being done to the films just now, or why it waits, and how much of it is ready.
    admin.get("looks/status") { _, _ in
      guard let looksJob = self.looksJob else {
        return try jsonResponse(LooksStatus(doing: nil, isLearning: false, films: LooksCount(), episodes: LooksCount()))
      }
      return try jsonResponse(try await looksJob.status())
    }

    // GET /admin/lan-address — best-effort LAN-routable URL the mobile app
    // can hit. The Host header is canonical: it's the exact address the
    // browser used to reach the server, so a phone on the same LAN can
    // also reach it. `getifaddrs` is only a fallback for the localhost
    // case (and is wrong inside Docker — the container only sees its own
    // bridge interface, not the host's 192.168.x.x).
    struct LANAddressResponse: Codable { let url: String? }
    let hostFieldName = HTTPField.Name("Host")
    let xfProtoFieldName = HTTPField.Name("X-Forwarded-Proto")
    admin.get("lan-address") { request, _ in
      let scheme: String = {
        let proto = request.headers.first { $0.name == xfProtoFieldName }?.value
          .lowercased()
        return (proto == "https") ? "https" : "http"
      }()
      let hostHeader =
        request.headers.first { $0.name == hostFieldName }?.value
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

      // Trust the Host header unless it's loopback (localhost / 127.0.0.1
      // / [::1]). Strip any port for the loopback check, then echo back
      // the original `host:port` form on a non-loopback hit.
      let bareHost: String = {
        if hostHeader.hasPrefix("[") {
          // IPv6 literal: `[::1]:8001` → `::1`
          if let close = hostHeader.firstIndex(of: "]") {
            return String(hostHeader[hostHeader.index(after: hostHeader.startIndex)..<close])
          }
        }
        return hostHeader.split(separator: ":").first.map(String.init) ?? hostHeader
      }()
      let isLoopback =
        bareHost.isEmpty || bareHost.lowercased() == "localhost"
        || bareHost == "127.0.0.1" || bareHost == "::1"

      if !isLoopback {
        return try jsonResponse(LANAddressResponse(url: "\(scheme)://\(hostHeader)"))
      }

      // Loopback fallback. On bare-metal macOS this finds en0; inside
      // Docker it returns the bridge IP, which is wrong for LAN access —
      // accepted limitation, the user should browse the admin UI via the
      // host's LAN IP rather than localhost when running containerised.
      let lanHost = Self.bestLANHost()
      let url = lanHost.map { "\(scheme)://\($0):\(self.config.port)" }
      return try jsonResponse(LANAddressResponse(url: url))
    }
  }

  /// Picks a LAN-routable IPv4 address from the host's network
  /// interfaces. Prefers `en*` (Wi-Fi/ethernet on macOS) over `eth*`/`wlan*`
  /// (Linux/Docker), rejects loopback (`127/8`) and link-local
  /// (`169.254/16`). Returns nil if nothing usable is found — the caller
  /// falls back to `window.location.origin`.
  private static func bestLANHost() -> String? {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else { return nil }
    defer { freeifaddrs(head) }

    var candidates: [(name: String, address: String)] = []
    var ptr: UnsafeMutablePointer<ifaddrs>? = first
    while let cur = ptr {
      defer { ptr = cur.pointee.ifa_next }
      // IFF_UP / IFF_LOOPBACK come through as Int on Glibc, Int32 on
      // Darwin — normalise both sides to Int32 for a portable bitmask.
      let flags = Int32(cur.pointee.ifa_flags)
      guard (flags & Int32(IFF_UP)) != 0, (flags & Int32(IFF_LOOPBACK)) == 0,
        let sa = cur.pointee.ifa_addr,
        sa.pointee.sa_family == sa_family_t(AF_INET)
      else { continue }

      // sockaddr length: IPv4 is fixed-size; sa_len isn't portable to Linux.
      let saLen = socklen_t(MemoryLayout<sockaddr_in>.size)
      var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      let result = getnameinfo(
        sa, saLen,
        &host, socklen_t(host.count),
        nil, 0, NI_NUMERICHOST
      )
      guard result == 0 else { continue }
      let address = String(cString: host)
      // Reject link-local AutoIP.
      if address.hasPrefix("169.254.") { continue }
      // Reject the 172.16/12 range — it's overwhelmingly Docker bridge
      // networks in practice, and a phone on the user's LAN can't reach
      // them. If a user genuinely has a 172.16/12 LAN they'd be browsing
      // the admin UI from that range too, in which case the Host-header
      // path catches it before we ever fall back here.
      if address.hasPrefix("172.") {
        let parts = address.split(separator: ".")
        if parts.count > 1, let second = Int(parts[1]), (16...31).contains(second) {
          continue
        }
      }

      let name = String(cString: cur.pointee.ifa_name)
      candidates.append((name: name, address: address))
    }

    // en* (macOS Wi-Fi/ethernet) first, then eth*/wlan* (Linux/Docker host),
    // then anything else. Within a tier, first match wins.
    func tier(_ name: String) -> Int {
      if name.hasPrefix("en") { return 0 }
      if name.hasPrefix("eth") || name.hasPrefix("wlan") { return 1 }
      return 2
    }
    return candidates.min { tier($0.name) < tier($1.name) }?.address
  }

  // MARK: - Settings Routes (BYOK)
  private func addSettingsRoutes(to router: RouterGroup<ServerContext>) {
    let settings = router.group("settings")

    struct KeysPayload: Codable {
      let anthropic_api_key: String?
      let omdb_api_key: String?
    }

    settings.post("keys") { request, context in
      let payload = try await request.decode(as: KeysPayload.self, context: context)
      if let v = payload.anthropic_api_key { self.config.anthropicApiKey = v }
      if let v = payload.omdb_api_key { self.config.omdbApiKey = v }
      let store = SettingsStore(db: self.movieService.fluent.db(), logger: self.logger)
      try await store.ensureTable()
      try await store.set("anthropic_api_key", self.config.anthropicApiKey ?? "")
      try await store.set("omdb_api_key", self.config.omdbApiKey ?? "")
      return try jsonResponse(["success": true])
    }

    // Single jellyfin-config endpoint — accepts either creds (url+username+password, server logs
    // in) or a pre-existing token (url+apiKey+userId). Persists, re-keys the runtime client.
    struct JellyfinPayload: Codable {
      let jellyfin_url: String?
      let jellyfin_api_key: String?
      let jellyfin_user_id: String?
      let jellyfin_username: String?
      let jellyfin_password: String?
    }

    struct JellyfinSaveResponse: Codable {
      let success: Bool
      let error: String?
      let userId: String?
      let serverName: String?
      let version: String?
      let localAddress: String?
    }

    settings.post("jellyfin") { request, context in
      let payload = try await request.decode(as: JellyfinPayload.self, context: context)
      let store = SettingsStore(db: self.movieService.fluent.db(), logger: self.logger)
      try await store.ensureTable()

      if let url = payload.jellyfin_url,
        let username = payload.jellyfin_username,
        let password = payload.jellyfin_password
      {
        // Creds path — log in to Jellyfin to obtain a token, persist encrypted password for auto-renew.
        do {
          let auth = try await JellyfinService.login(
            baseURL: url, username: username, password: password, httpClient: self.httpClient)
          let tmpSvc = JellyfinService(
            baseURL: url, apiKey: auth.token, userId: auth.userId, httpClient: self.httpClient)
          let info = try? await tmpSvc.getServerInfo()

          self.config.jellyfinUrl = url
          self.config.jellyfinApiKey = auth.token
          self.config.jellyfinUserId = auth.userId

          try await store.set("jellyfin_url", url)
          try await store.set("jellyfin_api_key", auth.token)
          try await store.set("jellyfin_user_id", auth.userId)
          try await store.set("jellyfin_username", username)
          let key = try SecretsManager.loadOrCreateKey(logger: self.logger)
          let enc = try SecretsManager.encryptString(password, key: key)
          try await store.set("jellyfin_password_enc", enc)

          self.movieService.reconfigureJellyfin(
            baseURL: url, apiKey: auth.token, userId: auth.userId)

          return try jsonResponse(
            JellyfinSaveResponse(
              success: true, error: nil, userId: auth.userId, serverName: info?.serverName,
              version: info?.version, localAddress: info?.localAddress))
        } catch {
          return try jsonResponse(
            JellyfinSaveResponse(
              success: false, error: error.localizedDescription, userId: nil, serverName: nil,
              version: nil, localAddress: nil))
        }
      }

      // Manual-token path — trust what the caller gave us.
      if let v = payload.jellyfin_url { self.config.jellyfinUrl = v }
      if let v = payload.jellyfin_api_key { self.config.jellyfinApiKey = v }
      if let v = payload.jellyfin_user_id { self.config.jellyfinUserId = v }
      try await store.set("jellyfin_url", self.config.jellyfinUrl)
      try await store.set("jellyfin_api_key", self.config.jellyfinApiKey)
      try await store.set("jellyfin_user_id", self.config.jellyfinUserId)
      self.movieService.reconfigureJellyfin(
        baseURL: self.config.jellyfinUrl, apiKey: self.config.jellyfinApiKey,
        userId: self.config.jellyfinUserId)
      return try jsonResponse(
        JellyfinSaveResponse(
          success: true, error: nil, userId: self.config.jellyfinUserId, serverName: nil,
          version: nil, localAddress: nil))
    }

    struct SettingsInfo: Codable {
      let jellyfin_url: String
      let jellyfin_api_key_set: Bool
      let jellyfin_user_id: String
      let jellyfin_username: String
      let anthropic_key_set: Bool
      let omdb_key_set: Bool
    }
    settings.get("info") { request, context in
      let store = SettingsStore(db: self.movieService.fluent.db(), logger: self.logger)
      try await store.ensureTable()
      let url = try await store.get("jellyfin_url") ?? self.config.jellyfinUrl
      let uid = try await store.get("jellyfin_user_id") ?? self.config.jellyfinUserId
      let api = (try await store.get("jellyfin_api_key")) ?? self.config.jellyfinApiKey
      let user = (try await store.get("jellyfin_username")) ?? ""
      let anth = (try await store.get("anthropic_api_key")) ?? (self.config.anthropicApiKey ?? "")
      let omdb = (try await store.get("omdb_api_key")) ?? (self.config.omdbApiKey ?? "")
      let info = SettingsInfo(
        jellyfin_url: url,
        jellyfin_api_key_set: !api.isEmpty,
        jellyfin_user_id: uid,
        jellyfin_username: user,
        anthropic_key_set: !anth.isEmpty,
        omdb_key_set: !omdb.isEmpty
      )
      return try jsonResponse(info)
    }

  }

  // MARK: - Onboarding status (first-run detection)

  private func addOnboardingRoutes(to router: RouterGroup<ServerContext>) {
    let onboarding = router.group("onboarding")
    struct OnboardingStatusResponse: Codable {
      let configured: Bool
      let has_jellyfin: Bool
      let has_anthropic_key: Bool
      let has_omdb_key: Bool
    }
    onboarding.get("status") { request, context in
      let store = SettingsStore(db: self.movieService.fluent.db(), logger: self.logger)
      try await store.ensureTable()
      let url = (try await store.get("jellyfin_url")) ?? self.config.jellyfinUrl
      let api = (try await store.get("jellyfin_api_key")) ?? self.config.jellyfinApiKey
      let uid = (try await store.get("jellyfin_user_id")) ?? self.config.jellyfinUserId
      let anth = (try await store.get("anthropic_api_key")) ?? (self.config.anthropicApiKey ?? "")
      let omdb = (try await store.get("omdb_api_key")) ?? (self.config.omdbApiKey ?? "")
      let hasJellyfin = !url.isEmpty && !api.isEmpty && !uid.isEmpty
      return try jsonResponse(OnboardingStatusResponse(
        configured: hasJellyfin,
        has_jellyfin: hasJellyfin,
        has_anthropic_key: !anth.isEmpty,
        has_omdb_key: !omdb.isEmpty
      ))
    }
  }
}

// MARK: - Response Types

struct SyncStatusResponse: Codable, Sendable {
  let isRunning: Bool
  let lastSyncAt: Date?
  let lastSyncDuration: TimeInterval?
  let moviesFound: Int
  let moviesUpdated: Int
  let moviesDeleted: Int
  let errors: [String]
}

struct ConnectionTestResponse: Codable, Sendable {
  let success: Bool
  let serverInfo: JellyfinServerInfo?
  let error: String?
}

struct ErrorResponse: Codable, Sendable {
  let error: String
  let message: String
  let status: Int
}
