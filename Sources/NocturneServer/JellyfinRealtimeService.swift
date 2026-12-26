import Foundation
import Logging
import WebSocketKit
import NIOCore
import NIOHTTP1

/// Listens to Jellyfin's `/socket` and refreshes the film list on every connect and every library
/// change. The announced ids are not used as films: they also cover episodes and folders.
final class JellyfinRealtimeService: @unchecked Sendable {
    private let config: NocturneConfiguration
    private let movieService: MovieService
    private let notes: NotesJob
    private let eventLoopGroup: EventLoopGroup
    private let logger: Logger

    private var socket: WebSocket?
    private var running = false

    /// Ids Jellyfin says were updated; empty for a plain refresh. One consumer, so refreshes never overlap.
    private let changes = AsyncStream<[String]>.makeStream()

    init(
        config: NocturneConfiguration,
        movieService: MovieService,
        notes: NotesJob,
        eventLoopGroup: EventLoopGroup,
        logger: Logger
    ) {
        self.config = config
        self.movieService = movieService
        self.notes = notes
        self.eventLoopGroup = eventLoopGroup
        self.logger = Logger(label: "JellyfinRealtime")
    }

    func start() {
        guard !running else { return }
        running = true
        Task { await self.runLoop() }
        Task { await self.refreshLoop() }
    }

    func stop() async {
        running = false
        changes.continuation.finish()
        do { try await socket?.close() } catch { }
        socket = nil
    }

    private func buildSocketURL() -> (scheme: String, host: String, port: Int, pathWithQuery: String)? {
        let base = config.jellyfinUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base) else { return nil }
        guard let scheme = url.scheme, let host = url.host else { return nil }
        let isSecure = (scheme.lowercased() == "https")
        let wsScheme = isSecure ? "wss" : "ws"
        let port = url.port ?? (isSecure ? 443 : 80)
        // Build /socket path with query
        var comps = URLComponents()
        comps.path = "/socket"
        var q: [URLQueryItem] = [
            URLQueryItem(name: "ApiKey", value: config.jellyfinApiKey),  // Jellyfin 12 refuses the older `api_key`
            URLQueryItem(name: "deviceId", value: "Nocturne-\(UUID().uuidString)"),
            URLQueryItem(name: "format", value: "json")
        ]
        // Some servers expect UserId as well; include if available
        if !config.jellyfinUserId.isEmpty { q.append(URLQueryItem(name: "UserId", value: config.jellyfinUserId)) }
        comps.queryItems = q
        let pathWithQuery = (comps.string ?? "/socket")
        return (wsScheme, host, port, pathWithQuery)
    }

    private func authHeader() -> HTTPHeaders {
        var headers = HTTPHeaders()
        let deviceId = "Nocturne-\(UUID().uuidString)"
        let auth = "MediaBrowser Client=\"Nocturne\", Device=\"Nocturne\", DeviceId=\"\(deviceId)\", Version=\"1.0.0\""
        headers.add(name: "X-Emby-Authorization", value: auth)
        return headers
    }

    private func runLoop() async {
        var backoff: TimeInterval = 1
        let maxBackoff: TimeInterval = 60
        while running {
            do {
                guard let (scheme, host, port, path) = buildSocketURL() else {
                    logger.warning("Realtime: Jellyfin URL not configured; retrying later")
                    try await Task.sleep(nanoseconds: 3_000_000_000)
                    continue
                }
                logger.info("Realtime: connecting to \(scheme)://\(host):\(port)/socket")  // query carries the api key; keep it out of the log
                let urlStr = "\(scheme)://\(host):\(port)\(path)"
                let closePromise = eventLoopGroup.next().makePromise(of: Void.self)
                do {
                    try await WebSocket.connect(to: urlStr, headers: authHeader(), on: eventLoopGroup) { [weak self] (ws: WebSocket) in
                        guard let self = self else { return }
                        self.socket = ws
                        ws.onText { [weak self] (_: WebSocket, text: String) in
                            Task { await self?.handleText(text) }
                        }
                        // Jellyfin ignores WebSocket pings and drops a client that stays silent for
                        // a minute, so its own KeepAlive message is needed as well.
                        ws.pingInterval = .seconds(30)
                        let keepAlive = ws.eventLoop.scheduleRepeatedTask(initialDelay: .seconds(1), delay: .seconds(25)) { _ in
                            ws.send("{\"MessageType\":\"KeepAlive\"}")
                        }
                        ws.onClose.whenComplete { _ in
                            keepAlive.cancel()
                            closePromise.succeed(())
                        }
                    }.get()
                } catch {
                    // A refused upgrade (proxy, wrong URL, server down) must still complete the
                    // promise; a leaked NIO promise is a fatal error in debug builds.
                    closePromise.fail(error)
                    throw error
                }
                // Reset backoff only after successful connect
                backoff = 1
                // Changes made while the socket was down are never sent again.
                changes.continuation.yield([])

                // Wait for close
                try await closePromise.futureResult.get()
                logger.warning("Realtime: socket closed")
                self.socket = nil
            } catch {
                logger.error("Realtime: connection error: \(String(describing: error))")
            }
            // Reconnect with backoff
            if running {
                let delay = UInt64(backoff * 1_000_000_000)
                logger.info("Realtime: reconnecting in \(Int(backoff))s")
                try? await Task.sleep(nanoseconds: delay)
                backoff = min(maxBackoff, backoff * 2)
            }
        }
    }

    private func handleText(_ text: String) async {
        guard let data = text.data(using: .utf8) else { return }
        do {
            let any = try JSONSerialization.jsonObject(with: data, options: [])
            guard let dict = any as? [String: Any] else { return }
            guard let type = dict["MessageType"] as? String else { return }

            switch type {
            case "LibraryChanged":
                guard let dataObj = dict["Data"] as? [String: Any] else { return }
                changes.continuation.yield((dataObj["ItemsUpdated"] as? [String]) ?? [])
            default:
                // Ignore other message types
                break
            }
        } catch {
            logger.debug("Realtime: failed to parse message: \(text.prefix(200)) ... error=\(error)")
        }
    }

    private func refreshLoop() async {
        for await updated in changes.stream {
            do {
                _ = try await movieService.syncWithJellyfin()
                for id in updated where try await movieService.isInLibrary(id) { await notes.note(id) }
            } catch {
                logger.error("Realtime: refresh failed: \(error)")
            }
        }
    }
}
