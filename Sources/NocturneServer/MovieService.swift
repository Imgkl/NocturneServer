import AsyncHTTPClient
import FluentKit
import Foundation
import HummingbirdFluent
import Logging

final class MovieService {
  let config: NocturneConfiguration
  let fluent: Fluent
  var jellyfinService: JellyfinService
  private let logger = Logger(label: "MovieService")

  /// Runs after every refresh of the film list. Set once at startup.
  var onRefresh: (@Sendable () -> Void)?

  // Sync status tracking
  private var isSyncing = false
  private var lastSyncAt: Date?
  private var lastSyncDuration: TimeInterval?
  private var lastSyncStats = SyncStats()

  init(
    config: NocturneConfiguration,
    fluent: Fluent,
    jellyfinService: JellyfinService
  ) {
    self.config = config
    self.fluent = fluent
    self.jellyfinService = jellyfinService
  }

  func isInLibrary(_ jellyfinId: String) async throws -> Bool {
    try await Movie.query(on: fluent.db()).filter(\.$jellyfinId == jellyfinId).count() > 0
  }

  /// Forgets a film that left Jellyfin. The owner's own word on it stays: Jellyfin gives a film the
  /// same id when it comes back. Returns true if it was there.
  func deleteMovieByJellyfinId(_ jellyfinId: String) async throws -> Bool {
    let db = fluent.db()
    guard let movie = try await Movie.query(on: db).filter(\.$jellyfinId == jellyfinId).first() else { return false }
    try await movie.delete(on: db)
    try await FilmNote.query(on: db).filter(\.$id == jellyfinId).delete()
    try await FilmMood.query(on: db).filter(\.$jellyfinId == jellyfinId).filter(\.$owner == false).delete()
    logger.info("Deleted movie with Jellyfin id \(jellyfinId)")
    return true
  }

  // MARK: - Reconfigure Jellyfin at runtime
  func reconfigureJellyfin(baseURL: String, apiKey: String, userId: String) {
    let httpClient = self.jellyfinService.httpClient
    self.jellyfinService = JellyfinService(
      baseURL: baseURL, apiKey: apiKey, userId: userId, httpClient: httpClient)
    logger.info("Jellyfin service reconfigured at runtime")
  }

  private func attemptAutoLoginAndUpdate() async throws -> Bool {
    let store = SettingsStore(db: fluent.db(), logger: logger)
    try await store.ensureTable()
    guard let url = try await store.get("jellyfin_url"),
      let username = try await store.get("jellyfin_username"),
      let encPwd = try await store.get("jellyfin_password_enc")
    else {
      return false
    }
    let key = try SecretsManager.loadOrCreateKey(logger: logger)
    let password = try SecretsManager.decryptString(encPwd, key: key)
    let httpClient = self.jellyfinService.httpClient
    do {
      let auth = try await JellyfinService.login(
        baseURL: url, username: username, password: password, httpClient: httpClient)
      try await store.set("jellyfin_api_key", auth.token)
      try await store.set("jellyfin_user_id", auth.userId)
      reconfigureJellyfin(baseURL: url, apiKey: auth.token, userId: auth.userId)
      return true
    } catch {
      logger.error("Auto-login failed: \(error)")
      return false
    }
  }

  // MARK: - Jellyfin Sync (ID-only reconciliation)

  /// A sync that would remove a large part of the library is more likely a missing drive than a clear-out.
  static func plausibleRemoval(gone: Int, of known: Int) -> Bool {
    gone <= max(25, known / 5)
  }

  func syncWithJellyfin(fullSync: Bool = false) async throws -> SyncStatusResponse {
    guard !isSyncing else {
      throw MovieServiceError.syncAlreadyRunning
    }

    isSyncing = true
    let startTime = Date()
    var stats = SyncStats()

    defer {
      isSyncing = false
      lastSyncAt = startTime
      lastSyncDuration = Date().timeIntervalSince(startTime)
      lastSyncStats = stats
    }

    logger.info("Starting Jellyfin sync (full: \(fullSync))")

    do {
      var stubs: [JellyfinService.MovieStub]
      do {
        stubs = try await jellyfinService.fetchAllMovieStubs()
      } catch let e as JellyfinError {
        switch e {
        case .httpError(let code, _):
          if code == 401 {
            let refreshed = try await attemptAutoLoginAndUpdate()
            if refreshed {
              stubs = try await jellyfinService.fetchAllMovieStubs()
            } else {
              throw e
            }
          } else {
            throw e
          }
        default:
          throw e
        }
      }
      // Without an answer everything stays as it was.
      var series: Set<String>?
      do { series = try await jellyfinService.fetchSeriesFilmIds() } catch { logger.warning("Jellyfin's collections could not be read: \(error)") }
      stats.moviesFound = stubs.count
      self.lastSyncStats = stats

      let now = Date()
      let jellyfinIds = Set(stubs.map(\.id))

      // Upsert movies: insert new IDs, bump last_seen_at and the watched flag on existing.
      for stub in stubs {
        let jid = stub.id
        do {
          if let existing = try await Movie.query(on: fluent.db())
            .filter(\.$jellyfinId == jid)
            .first()
          {
            existing.lastSeenAt = now
            existing.played = stub.played
            existing.lastPlayedDate = stub.lastPlayedDate
            existing.backdropTag = stub.backdropTag
            if let series { existing.inSeries = series.contains(jid) }
            try await existing.save(on: fluent.db())
            stats.moviesUpdated += 1
          } else {
            let movie = Movie(jellyfinId: jid, lastSeenAt: now, played: stub.played)
            movie.lastPlayedDate = stub.lastPlayedDate
            movie.backdropTag = stub.backdropTag
            movie.inSeries = series?.contains(jid) ?? false
            try await movie.save(on: fluent.db())
            stats.moviesUpdated += 1
          }
          self.lastSyncStats = stats
        } catch {
          stats.errors.append("Failed to sync movie \(jid): \(error)")
          logger.error("Failed to sync movie \(jid): \(error)")
          self.lastSyncStats = stats
        }
      }

      // Delete movies that no longer exist in Jellyfin
      do {
        let allDbMovies = try await Movie.query(on: fluent.db()).all()
        var orphaned = allDbMovies.filter { !jellyfinIds.contains($0.jellyfinId) }
        if !Self.plausibleRemoval(gone: orphaned.count, of: allDbMovies.count) {
          stats.errors.append("Jellyfin is missing \(orphaned.count) of \(allDbMovies.count) films; kept them all")
          logger.error("Jellyfin is missing \(orphaned.count) of \(allDbMovies.count) films, which looks like an unmounted drive; nothing removed")
          orphaned = []
        }
        if !orphaned.isEmpty {
          logger.info("Deleting \(orphaned.count) movies no longer present in Jellyfin")
        }
        for movie in orphaned {
          do {
            _ = try await deleteMovieByJellyfinId(movie.jellyfinId)
            stats.moviesDeleted += 1
            self.lastSyncStats = stats
          } catch {
            stats.errors.append("Failed to delete movie \(movie.jellyfinId): \(error)")
            logger.error("Failed to delete orphaned movie \(movie.jellyfinId): \(error)")
            self.lastSyncStats = stats
          }
        }
      } catch {
        stats.errors.append("Cleanup step failed: \(error)")
        logger.error("Cleanup of orphaned movies failed: \(error)")
      }

      onRefresh?()
      logger.info(
        "Jellyfin sync completed: \(stats.moviesFound) found, \(stats.moviesUpdated) updated, \(stats.moviesDeleted) deleted"
      )
    } catch {
      stats.errors.append("Sync failed: \(error)")
      logger.error("Jellyfin sync failed: \(error)")
      throw error
    }

    return SyncStatusResponse(
      isRunning: false,
      lastSyncAt: startTime,
      lastSyncDuration: Date().timeIntervalSince(startTime),
      moviesFound: stats.moviesFound,
      moviesUpdated: stats.moviesUpdated,
      moviesDeleted: stats.moviesDeleted,
      errors: stats.errors
    )
  }

  func getSyncStatus() async throws -> SyncStatusResponse {
    return SyncStatusResponse(
      isRunning: isSyncing,
      lastSyncAt: lastSyncAt,
      lastSyncDuration: lastSyncDuration,
      moviesFound: lastSyncStats.moviesFound,
      moviesUpdated: lastSyncStats.moviesUpdated,
      moviesDeleted: lastSyncStats.moviesDeleted,
      errors: lastSyncStats.errors
    )
  }

  func testJellyfinConnection() async throws -> ConnectionTestResponse {
    do {
      let isConnected = try await jellyfinService.testConnection()
      if isConnected {
        let serverInfo = try await jellyfinService.getServerInfo()
        return ConnectionTestResponse(success: true, serverInfo: serverInfo, error: nil)
      } else {
        return ConnectionTestResponse(
          success: false, serverInfo: nil, error: "Authentication failed")
      }
    } catch {
      return ConnectionTestResponse(
        success: false, serverInfo: nil, error: error.localizedDescription)
    }
  }

}

// MARK: - Supporting Types

private struct SyncStats {
  var moviesFound: Int = 0
  var moviesUpdated: Int = 0
  var moviesDeleted: Int = 0
  var errors: [String] = []
}

enum MovieServiceError: Error, CustomStringConvertible {
  case syncAlreadyRunning

  var description: String {
    switch self {
    case .syncAlreadyRunning:
      return "Sync is already running"
    }
  }
}
