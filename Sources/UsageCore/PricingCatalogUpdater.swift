import Foundation
import Synchronization

public struct PricingCatalogCacheEnvelope: VersionedJSONPayload, Equatable, Sendable {
    public let version: Int
    public let revision: Int
    public let fetchedAt: Date
    public let etag: String?
    public let sourceURL: String
    public let catalogJSON: String

    public init(
        version: Int = 1,
        revision: Int,
        fetchedAt: Date,
        etag: String?,
        sourceURL: String,
        catalogJSON: String
    ) {
        self.version = version
        self.revision = revision
        self.fetchedAt = fetchedAt
        self.etag = etag
        self.sourceURL = sourceURL
        self.catalogJSON = catalogJSON
    }
}

public struct CatalogHTTPResponse: Sendable, Equatable {
    public let statusCode: Int
    public let data: Data
    public let etag: String?

    public init(statusCode: Int, data: Data, etag: String? = nil) {
        self.statusCode = statusCode
        self.data = data
        self.etag = etag
    }
}

public enum PricingCatalogFetchError: Error, Sendable, Equatable {
    case untrustedURL(String)
    case invalidResponse
    case payloadTooLarge(Int)
    case redirectLimitExceeded
    case httpError(Int)
}

public typealias CatalogFetchTransport = @Sendable (
    _ url: URL,
    _ etag: String?,
    _ timeout: TimeInterval
) async throws -> CatalogHTTPResponse

/// Silent background hot-updater for `shared/pricing-catalog.json`.
/// Enforces HTTPS host allowlist, redirect validation, 512 KB streaming byte cap,
/// ETag conditional requests, 12h TTL, 15m failure backoff, single-flight guard,
/// and fail-closed validation before activating or caching any catalog revision.
public final class PricingCatalogUpdater: Sendable {
    public static let defaultSourceURL = URL(
        string: "https://raw.githubusercontent.com/cassianpan/antigravity-usage-monitor/main/shared/pricing-catalog.json"
    )!

    public static let trustedCatalogHosts: Set<String> = [
        "raw.githubusercontent.com",
    ]

    public static let defaultRefreshInterval: TimeInterval = 12 * 3600
    public static let defaultFailureBackoff: TimeInterval = 15 * 60
    public static let defaultRequestTimeout: TimeInterval = 10.0
    public static let maxRedirects: Int = 3

    public static var defaultCacheURL: URL {
        UsageLedger.defaultStorageDirectory
            .appendingPathComponent("usage-monitor-pricing-catalog-v1.json", isDirectory: false)
    }

    public static func isTrustedCatalogURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              let host = url.host?.lowercased(),
              trustedCatalogHosts.contains(host) else {
            return false
        }
        if let port = url.port, port != 443 {
            return false
        }
        return true
    }

    public static func shouldFollowRedirect(to url: URL?, hopCount: Int) -> Bool {
        guard hopCount < maxRedirects, let url else { return false }
        return isTrustedCatalogURL(url)
    }

    private struct State: Sendable {
        var hasLoadedCache: Bool = false
        var isInFlight: Bool = false
        var isReadOnlyFutureVersion: Bool = false
        var lastSuccessfulFetchAt: Date? = nil
        var lastFailedAttemptAt: Date? = nil
        var etag: String? = nil
        var cachedRevision: Int? = nil
        var cachedCatalogJSON: String? = nil
    }

    public let sourceURL: URL
    public let cacheURL: URL
    public let refreshInterval: TimeInterval
    public let failureBackoff: TimeInterval
    public let requestTimeout: TimeInterval
    public let remoteRefreshEnabled: Bool

    private let registry: ModelCatalogRegistry
    private let transport: CatalogFetchTransport
    private let state = Mutex<State>(State())

    public init(
        sourceURL: URL = PricingCatalogUpdater.defaultSourceURL,
        cacheURL: URL = PricingCatalogUpdater.defaultCacheURL,
        registry: ModelCatalogRegistry = .shared,
        refreshInterval: TimeInterval = PricingCatalogUpdater.defaultRefreshInterval,
        failureBackoff: TimeInterval = PricingCatalogUpdater.defaultFailureBackoff,
        requestTimeout: TimeInterval = PricingCatalogUpdater.defaultRequestTimeout,
        remoteRefreshEnabled: Bool = true,
        transport: CatalogFetchTransport? = nil
    ) {
        self.sourceURL = sourceURL
        self.cacheURL = cacheURL
        self.registry = registry
        self.refreshInterval = max(1, refreshInterval)
        self.failureBackoff = max(1, failureBackoff)
        self.requestTimeout = max(1, requestTimeout)
        self.remoteRefreshEnabled = remoteRefreshEnabled
        self.transport = transport ?? Self.defaultFetchTransport
    }

    /// Synchronously loads the local disk cache if valid and strictly newer than (or equal to) the embedded revision.
    /// Returns `true` if a newer revision was activated in `registry`.
    @discardableResult
    public func loadCachedCatalogIfNewer(now: Date = Date()) -> Bool {
        let loadResult: VersionedJSONLoadResult<PricingCatalogCacheEnvelope> = VersionedJSONFileStore.load(
            from: cacheURL,
            supportedVersion: 1,
            now: now,
            dateDecodingStrategy: .iso8601
        )

        switch loadResult {
        case .empty:
            state.withLock { $0.hasLoadedCache = true }
            return false
        case .futureVersion:
            state.withLock { s in
                s.hasLoadedCache = true
                s.isReadOnlyFutureVersion = true
            }
            return false
        case .unreadable:
            state.withLock { $0.hasLoadedCache = true }
            return false
        case .loaded(let envelope):
            let rawData = Data(envelope.catalogJSON.utf8)
            guard rawData.count <= CompiledModelCatalog.maxPayloadBytes else {
                state.withLock { $0.hasLoadedCache = true }
                return false
            }
            do {
                let activated = try registry.applyCatalogData(rawData)
                let cleanEtag = Self.sanitizeETag(envelope.etag)
                let effectiveRev = activated?.revision ?? max(envelope.revision, registry.current.revision)
                state.withLock { s in
                    s.hasLoadedCache = true
                    s.lastSuccessfulFetchAt = envelope.fetchedAt
                    s.etag = cleanEtag
                    s.cachedRevision = effectiveRev
                    s.cachedCatalogJSON = envelope.catalogJSON
                }
                return activated != nil
            } catch {
                // Embedded catalog is newer than disk cache or cached payload failed fail-closed validation:
                // keep embedded/current active without trusting stale ETag or fetchedAt.
                state.withLock { $0.hasLoadedCache = true }
                return false
            }
        }
    }

    /// Fetches remote catalog when stale (or when `force == true`), validates fail-closed, activates in memory,
    /// and atomically persists to the `0600` cache file. Returns `true` only when the active catalog actually changed.
    @discardableResult
    public func refreshIfStale(force: Bool = false, now: Date = Date()) async -> Bool {
        guard remoteRefreshEnabled else { return false }

        let needsInitialCacheLoad = state.withLock { !$0.hasLoadedCache }
        if needsInitialCacheLoad {
            _ = loadCachedCatalogIfNewer(now: now)
        }

        let beginCheck: (proceed: Bool, etag: String?) = state.withLock { s in
            if s.isInFlight {
                return (false, nil)
            }
            if !force {
                if let lastFail = s.lastFailedAttemptAt, now.timeIntervalSince(lastFail) < failureBackoff {
                    return (false, nil)
                }
                if let lastOK = s.lastSuccessfulFetchAt, now.timeIntervalSince(lastOK) < refreshInterval {
                    return (false, nil)
                }
            }
            s.isInFlight = true
            return (true, s.etag)
        }

        guard beginCheck.proceed else { return false }
        defer {
            state.withLock { $0.isInFlight = false }
        }

        let response: CatalogHTTPResponse
        do {
            response = try await transport(sourceURL, beginCheck.etag, requestTimeout)
        } catch {
            state.withLock { $0.lastFailedAttemptAt = now }
            return false
        }

        if response.statusCode == 304 {
            let envelopeToSave: PricingCatalogCacheEnvelope? = state.withLock { s in
                s.lastSuccessfulFetchAt = now
                s.lastFailedAttemptAt = nil
                if let nextEtag = Self.sanitizeETag(response.etag) {
                    s.etag = nextEtag
                }
                guard !s.isReadOnlyFutureVersion,
                      let cachedJSON = s.cachedCatalogJSON,
                      let cachedRev = s.cachedRevision else {
                    return nil
                }
                return PricingCatalogCacheEnvelope(
                    version: 1,
                    revision: cachedRev,
                    fetchedAt: now,
                    etag: s.etag,
                    sourceURL: sourceURL.absoluteString,
                    catalogJSON: cachedJSON
                )
            }
            if let envelopeToSave {
                persistEnvelope(envelopeToSave)
            }
            return false
        }

        guard response.statusCode == 200 else {
            state.withLock { $0.lastFailedAttemptAt = now }
            return false
        }

        guard !response.data.isEmpty,
              response.data.count <= CompiledModelCatalog.maxPayloadBytes,
              let catalogJSON = String(data: response.data, encoding: .utf8) else {
            state.withLock { $0.lastFailedAttemptAt = now }
            return false
        }

        do {
            let activated = try registry.applyCatalogData(response.data)
            let cleanEtag = Self.sanitizeETag(response.etag)
            let activeSnapshot = activated ?? registry.current
            let activeRev = activeSnapshot.revision
            let activeJSON = String(data: activeSnapshot.rawData, encoding: .utf8) ?? catalogJSON
            let envelopeToSave: PricingCatalogCacheEnvelope? = state.withLock { s in
                s.lastSuccessfulFetchAt = now
                s.lastFailedAttemptAt = nil
                s.etag = cleanEtag
                s.cachedRevision = activeRev
                s.cachedCatalogJSON = activeJSON
                guard !s.isReadOnlyFutureVersion else { return nil }
                return PricingCatalogCacheEnvelope(
                    version: 1,
                    revision: activeRev,
                    fetchedAt: now,
                    etag: cleanEtag,
                    sourceURL: sourceURL.absoluteString,
                    catalogJSON: activeJSON
                )
            }
            if let envelopeToSave {
                persistEnvelope(envelopeToSave)
            }
            return activated != nil
        } catch {
            state.withLock { $0.lastFailedAttemptAt = now }
            return false
        }
    }

    private func persistEnvelope(_ envelope: PricingCatalogCacheEnvelope) {
        guard let encoded = VersionedJSONFileStore.encode(envelope, dateEncodingStrategy: .iso8601) else {
            return
        }
        _ = VersionedJSONFileStore.saveData(encoded, to: cacheURL)
    }

    private static func sanitizeETag(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 256 else { return nil }
        let safe = trimmed.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x20 && scalar.value <= 0x7E
        }
        return safe ? trimmed : nil
    }

    public static func defaultFetchTransport(
        url: URL,
        etag: String?,
        timeout: TimeInterval
    ) async throws -> CatalogHTTPResponse {
        guard isTrustedCatalogURL(url) else {
            throw PricingCatalogFetchError.untrustedURL(url.absoluteString)
        }

        let taskBox = Mutex<URLSessionDataTask?>(nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let config = URLSessionConfiguration.ephemeral
                config.urlCache = nil
                config.httpCookieStorage = nil
                config.httpShouldSetCookies = false
                config.requestCachePolicy = .reloadIgnoringLocalCacheData
                config.timeoutIntervalForRequest = timeout
                config.timeoutIntervalForResource = timeout

                let delegate = CatalogDownloadDelegate(
                    maxBytes: CompiledModelCatalog.maxPayloadBytes,
                    continuation: continuation
                )
                let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
                request.httpMethod = "GET"
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                request.setValue("AntigravityUsageMonitor", forHTTPHeaderField: "User-Agent")
                if let cleanEtag = sanitizeETag(etag) {
                    request.setValue(cleanEtag, forHTTPHeaderField: "If-None-Match")
                }

                delegate.session = session
                let dataTask = session.dataTask(with: request)
                taskBox.withLock { $0 = dataTask }
                dataTask.resume()
            }
        } onCancel: {
            taskBox.withLock { $0?.cancel() }
        }
    }
}

private final class CatalogDownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let maxBytes: Int
    private let continuation: CheckedContinuation<CatalogHTTPResponse, any Error>
    private var finished = false
    private var redirectCount = 0
    private var httpResponse: HTTPURLResponse?
    private var buffer = Data()
    var session: URLSession?

    init(
        maxBytes: Int,
        continuation: CheckedContinuation<CatalogHTTPResponse, any Error>
    ) {
        self.maxBytes = maxBytes
        self.continuation = continuation
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        let currentHops = redirectCount
        let allowed = PricingCatalogUpdater.shouldFollowRedirect(to: request.url, hopCount: currentHops)
        if allowed {
            redirectCount += 1
        }
        lock.unlock()

        guard allowed else {
            completionHandler(nil)
            if currentHops >= PricingCatalogUpdater.maxRedirects {
                finish(.failure(PricingCatalogFetchError.redirectLimitExceeded))
            } else {
                finish(.failure(PricingCatalogFetchError.untrustedURL(request.url?.absoluteString ?? "")))
            }
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(.failure(PricingCatalogFetchError.invalidResponse))
            return
        }
        if http.expectedContentLength > Int64(maxBytes) {
            completionHandler(.cancel)
            finish(.failure(PricingCatalogFetchError.payloadTooLarge(Int(min(http.expectedContentLength, Int64(Int.max))))))
            return
        }
        lock.lock()
        httpResponse = http
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let projectedSize = buffer.count + data.count
        if projectedSize > maxBytes {
            lock.unlock()
            dataTask.cancel()
            finish(.failure(PricingCatalogFetchError.payloadTooLarge(projectedSize)))
            return
        }
        buffer.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error {
            finish(.failure(error))
            return
        }
        lock.lock()
        let response = httpResponse
        let data = buffer
        lock.unlock()

        guard let response else {
            finish(.failure(PricingCatalogFetchError.invalidResponse))
            return
        }
        let etag = response.value(forHTTPHeaderField: "ETag")
        finish(.success(CatalogHTTPResponse(statusCode: response.statusCode, data: data, etag: etag)))
    }

    private func finish(_ result: Result<CatalogHTTPResponse, any Error>) {
        lock.lock()
        let isFirst = !finished
        if isFirst { finished = true }
        lock.unlock()
        guard isFirst else { return }
        session?.finishTasksAndInvalidate()
        continuation.resume(with: result)
    }
}
