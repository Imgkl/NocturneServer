import Hummingbird
import NIOCore

/// What a route gets beside the request: also who is asking.
struct ServerContext: RequestContext, RemoteAddressRequestContext {
    var coreContext: CoreRequestContextStorage
    let remoteAddress: SocketAddress?
    private let channel: (any Channel)?

    init(source: ApplicationRequestContextSource) {
        coreContext = .init(source: source)
        remoteAddress = source.channel.remoteAddress
        channel = source.channel
    }

    /// Takes nothing more from whoever is asking. The answer still goes out, then the connection is closed.
    func stopReading() { channel?.close(mode: .input, promise: nil) }
}
