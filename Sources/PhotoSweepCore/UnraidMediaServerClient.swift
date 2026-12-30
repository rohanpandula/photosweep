import Foundation

public struct MediaServerWarmStatus: Codable, Hashable, Sendable {
    public let jobId: String
    public let status: String
    public let total: Int
    public let processed: Int
    public let cachedHits: Int
    public let generated: Int
    public let failed: Int
    public let cacheBytes: Int64
    public let ratePerSec: Double

    public var isRunning: Bool {
        status == "running"
    }

    public var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1.0, max(0.0, Double(processed) / Double(total)))
    }

    public init(
        jobId: String = "",
        status: String = "idle",
        total: Int = 0,
        processed: Int = 0,
        cachedHits: Int = 0,
        generated: Int = 0,
        failed: Int = 0,
        cacheBytes: Int64 = 0,
        ratePerSec: Double = 0
    ) {
        self.jobId = jobId
        self.status = status
        self.total = total
        self.processed = processed
        self.cachedHits = cachedHits
        self.generated = generated
        self.failed = failed
        self.cacheBytes = cacheBytes
        self.ratePerSec = ratePerSec
    }
}

public struct MediaServerHealth: Codable, Hashable, Sendable {
    public let ok: Bool
    public let cachedCount: Int
    public let cacheBytes: Int64
    public let activeJob: MediaServerWarmStatus?

    public init(ok: Bool, cachedCount: Int = 0, cacheBytes: Int64 = 0, activeJob: MediaServerWarmStatus? = nil) {
        self.ok = ok
        self.cachedCount = cachedCount
        self.cacheBytes = cacheBytes
        self.activeJob = activeJob
    }
}

private struct ProvenanceBatchRequest: Encodable {
    let paths: [String]
    let computeMissing: Bool
}

private struct ProvenanceBatchResponse: Decodable {
    let items: [String: ImageProvenance]
}

private struct WarmRequest: Encodable {
    let paths: [String]
    let maxSide: Int
}

public enum UnraidMediaServerClient {
    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 8.0
        cfg.timeoutIntervalForResource = 15.0
        return URLSession(configuration: cfg)
    }()

    public static func normalizedBaseURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host != nil else {
            return nil
        }
        return url
    }

    public static func relativeNasPath(nasPath: String?, nasRootPath: String) -> String? {
        guard let nasPath, !nasPath.isEmpty else { return nil }
        var root = nasRootPath.trimmingCharacters(in: .whitespacesAndNewlines)
        while root.hasSuffix("/") && root.count > 1 {
            root.removeLast()
        }
        guard !root.isEmpty else { return nil }
        let prefix = root == "/" ? "/" : root + "/"
        guard nasPath.hasPrefix(prefix) else { return nil }
        let rel = String(nasPath.dropFirst(prefix.count))
        guard !rel.isEmpty, !rel.hasPrefix("/"), !rel.contains("\0") else { return nil }
        let parts = rel.split(separator: "/", omittingEmptySubsequences: false)
        if parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) {
            return nil
        }
        return rel
    }

    /// Returns unique NAS-relative paths prioritized so oversized TIFFs/photos warm first,
    /// followed by huge videos, RAW+JPEG pairs, burst frames, and standalone RAWs.
    public static func prioritizedWarmPaths(items: [MediaItem], nasRootPath: String) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        func add(_ path: String?) {
            guard let rel = relativeNasPath(nasPath: path, nasRootPath: nasRootPath),
                  !seen.contains(rel) else { return }
            seen.insert(rel)
            result.append(rel)
        }

        let largePhotos = items
            .filter { $0.category == .largePhotos }
            .sorted { $0.totalBytes > $1.totalBytes }
        for item in largePhotos { add(item.nasBackupPath) }

        let hugeVideos = items
            .filter { $0.category == .hugeVideos }
            .sorted { $0.totalBytes > $1.totalBytes }
        for item in hugeVideos { add(item.nasBackupPath) }

        let rawPairs = items
            .filter { $0.category == .rawPlusJpeg }
            .sorted { $0.totalBytes > $1.totalBytes }
        for item in rawPairs {
            add(item.nasBackupPath)
            add(item.companionNasBackupPath)
        }

        let bursts = items
            .filter { $0.category == .bursts }
            .sorted { $0.totalBytes > $1.totalBytes }
        for item in bursts {
            add(item.nasBackupPath)
            for f in item.burstFrames { add(f.nasBackupPath) }
        }

        let standaloneRaw = items
            .filter { $0.category == .standaloneRaw }
            .sorted { $0.totalBytes > $1.totalBytes }
        for item in standaloneRaw { add(item.nasBackupPath) }

        return result
    }

    public static func makeQueryURL(baseURL: URL, path: String, queryItems: [(String, String)] = []) -> URL? {
        guard var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        let basePath = comps.path.hasSuffix("/") ? String(comps.path.dropLast()) : comps.path
        comps.path = basePath + path
        if !queryItems.isEmpty {
            // Strictly encode '+' and reserved query delimiters so urllib parse_qs never turns '+' into space.
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "+&=#")
            comps.percentEncodedQuery = queryItems.map { key, value in
                let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
                let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
                return "\(k)=\(v)"
            }.joined(separator: "&")
        }
        return comps.url
    }

    public static func checkHealth(baseURL: URL) async -> MediaServerHealth? {
        guard let url = makeQueryURL(baseURL: baseURL, path: "/health") else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2.5)
        req.httpMethod = "GET"
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return nil
        }
        return try? JSONDecoder().decode(MediaServerHealth.self, from: data)
    }

    public static func fetchThumbnailData(baseURL: URL, relativePath: String, maxSide: Int = 640) async -> Data? {
        let clamped = max(128, min(1600, maxSide))
        guard let url = makeQueryURL(
            baseURL: baseURL,
            path: "/thumb",
            queryItems: [("path", relativePath), ("size", String(clamped))]
        ) else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8.0)
        req.httpMethod = "GET"
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              !data.isEmpty else {
            return nil
        }
        return data
    }

    public static func fetchProvenanceBatch(
        baseURL: URL,
        relativePaths: [String],
        computeMissing: Bool
    ) async -> [String: ImageProvenance] {
        guard !relativePaths.isEmpty,
              let url = makeQueryURL(baseURL: baseURL, path: "/provenance/batch") else {
            return [:]
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8.0)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let body = try? JSONEncoder().encode(ProvenanceBatchRequest(paths: relativePaths, computeMissing: computeMissing)) else {
            return [:]
        }
        req.httpBody = body
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(ProvenanceBatchResponse.self, from: data) else {
            return [:]
        }
        return decoded.items
    }

    public static func startWarm(baseURL: URL, relativePaths: [String], maxSide: Int = 640) async -> MediaServerWarmStatus? {
        guard let url = makeQueryURL(baseURL: baseURL, path: "/warm") else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15.0)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let body = try? JSONEncoder().encode(WarmRequest(paths: relativePaths, maxSide: maxSide)) else {
            return nil
        }
        req.httpBody = body
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return nil
        }
        return try? JSONDecoder().decode(MediaServerWarmStatus.self, from: data)
    }

    public static func fetchWarmStatus(baseURL: URL) async -> MediaServerWarmStatus? {
        guard let url = makeQueryURL(baseURL: baseURL, path: "/warm/status") else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4.0)
        req.httpMethod = "GET"
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            return nil
        }
        return try? JSONDecoder().decode(MediaServerWarmStatus.self, from: data)
    }

    public static func cancelWarm(baseURL: URL) async -> MediaServerWarmStatus? {
        guard let url = makeQueryURL(baseURL: baseURL, path: "/warm/cancel") else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4.0)
        req.httpMethod = "POST"
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            return nil
        }
        return try? JSONDecoder().decode(MediaServerWarmStatus.self, from: data)
    }
}
