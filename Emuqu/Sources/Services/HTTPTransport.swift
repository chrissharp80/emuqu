import Foundation

/// Sends one HTTP request and returns the reply.
///
/// Every web-API client in `Services/` (Overpass, MET Norway, Tavily and
/// Anthropic's web search, OpenTopoData) sends through one of these, handed to it by its initialiser
/// or entry point: `live` in the app, a stub in tests, so a test drives the
/// client's real request building and reply parsing without the network.
struct HTTPTransport: Sendable {
    /// Sends the request and returns the body and response, or throws the
    /// transport error (no connection, timeout, cancellation).
    let send: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// Sends through `session`.
    static var live: HTTPTransport {
        HTTPTransport { request in try await session.data(for: request) }
    }

    /// An ephemeral session with no response cache: these requests carry the
    /// user's coordinates and search queries in their URLs, which a disk cache
    /// would keep in the clear, outside the app's sealed stores. Ephemeral
    /// also keeps cookies and credentials in memory only.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()
}
