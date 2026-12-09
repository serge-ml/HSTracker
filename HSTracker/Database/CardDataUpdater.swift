import Foundation

final class CardDataUpdater {
    static let shared = CardDataUpdater(
        cacheDirectory: Paths.HSTracker.appendingPathComponent("card-data", isDirectory: true)
    )

    private static let variants = ["CardDefs.xml", "CardDefs.Bacon.xml", "CardDefs.Lettuce.xml"]
    private static let nextCheckKey = "cardDataNextCheck"
    private static let retryInterval: TimeInterval = 30 * 60
    private static let checkInterval: TimeInterval = 6 * 60 * 60
    private static let bundleVersionFile = Bundle.main.url(forResource: "cards-version", withExtension: "txt")

    private let cacheDirectory: URL
    private let session: URLSession
    private let fileManager = FileManager.default

    init(cacheDirectory: URL, session: URLSession? = nil) {
        self.cacheDirectory = cacheDirectory
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 10 * 60
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = session ?? URLSession(configuration: configuration)
    }

    static var bundledVersion: Int? {
        guard let url = bundleVersionFile, let text = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        return version(from: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func start() {
        guard let bundledVersion = Self.bundledVersion else { return }
        Task.detached(priority: .utility) {
            while !Task.isCancelled {
                let nextCheck = UserDefaults.standard.object(forKey: Self.nextCheckKey) as? Date ?? .distantPast
                let wait = min(nextCheck.timeIntervalSinceNow, Self.checkInterval)
                if wait > 0 {
                    do {
                        try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    } catch {
                        return
                    }
                    continue
                }

                UserDefaults.standard.set(Date().addingTimeInterval(Self.retryInterval), forKey: Self.nextCheckKey)
                do {
                    try await self.refresh(bundledVersion: bundledVersion)
                    UserDefaults.standard.set(Date().addingTimeInterval(Self.checkInterval), forKey: Self.nextCheckKey)
                } catch {
                    logger.warning("Could not update Hearthstone card data: \(error.localizedDescription)")
                }
            }
        }
    }

    func cachedReader(newerThan bundledVersion: Int) -> (version: Int, reader: CardDefsReader)? {
        for entry in cachedVersions() where entry.version > bundledVersion {
            if let reader = validReader(at: entry.url) {
                return (entry.version, reader)
            }
        }
        return nil
    }

    func refresh(bundledVersion: Int) async throws {
        let stagingDirectory = fileManager.temporaryDirectory.appendingPathComponent(
            "HSTracker-card-data-\(UUID().uuidString)", isDirectory: true
        )
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: stagingDirectory) }

        let tagsURL = URL(string: "https://api.github.com/repos/HearthSim/hsdata/tags?per_page=100")!
        let tagsFile = stagingDirectory.appendingPathComponent("tags.json")
        try await download(tagsURL, to: tagsFile, maximumBytes: 1_048_576)
        let tags = try JSONDecoder().decode([Tag].self, from: Data(contentsOf: tagsFile))
        guard let latestVersion = tags.compactMap({ Self.version(from: $0.name) }).max() else {
            throw UpdateError.invalidTagList
        }

        let installedVersion = cachedReader(newerThan: bundledVersion)?.version ?? bundledVersion
        guard latestVersion > installedVersion else { return }

        let transcoder = CardDefsTranscoder()
        let sourceRoot = URL(string: "https://raw.githubusercontent.com/HearthSim/hsdata/\(latestVersion)/")!
        for variant in Self.variants {
            let source = stagingDirectory.appendingPathComponent(variant)
            try await download(sourceRoot.appendingPathComponent(variant), to: source, maximumBytes: 128 * 1_048_576)
            try autoreleasepool { try transcoder.addSource(source, expectedBuild: latestVersion) }
            try fileManager.removeItem(at: source)
        }

        let binary = stagingDirectory.appendingPathComponent("CardDefs.bin")
        _ = try transcoder.write(to: binary)
        guard validReader(at: binary) != nil else { throw UpdateError.invalidDatabase }

        try fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let target = cacheDirectory.appendingPathComponent("\(latestVersion).bin")
        try Data(contentsOf: binary, options: .mappedIfSafe).write(to: target, options: .atomic)
        for entry in cachedVersions().dropFirst(2) {
            try? fileManager.removeItem(at: entry.url)
        }
        logger.info("Cached Hearthstone card data \(latestVersion) for the next launch")
    }

    private struct Tag: Decodable {
        let name: String
    }

    private enum UpdateError: LocalizedError {
        case badDownload(String)
        case invalidTagList
        case invalidDatabase

        var errorDescription: String? {
            switch self {
            case let .badDownload(file): return "Invalid response for \(file)"
            case .invalidTagList: return "HearthSim returned no numeric card build tags"
            case .invalidDatabase: return "The downloaded card database could not be read"
            }
        }
    }

    private static func version(from text: String) -> Int? {
        guard let version = Int(text), version > 0, String(version) == text else { return nil }
        return version
    }

    private func cachedVersions() -> [(version: Int, url: URL)] {
        let files = try? fileManager.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil)
        return (files ?? []).compactMap { url -> (version: Int, url: URL)? in
            guard url.pathExtension == "bin",
                  let version = Self.version(from: url.deletingPathExtension().lastPathComponent) else { return nil }
            return (version, url)
        }.sorted { $0.version > $1.version }
    }

    private func validReader(at url: URL) -> CardDefsReader? {
        guard let reader = CardDefsReader(url: url), reader.entityCount > 0,
              reader.languageIndex(of: "enUS") != nil else { return nil }
        return reader
    }

    private func download(_ url: URL, to destination: URL, maximumBytes: Int) async throws {
        var request = URLRequest(url: url)
        request.setValue("HSTracker-Arena", forHTTPHeaderField: "User-Agent")
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            session.downloadTask(with: request) { localURL, response, error in
                do {
                    if let error { throw error }
                    guard let localURL, let response = response as? HTTPURLResponse,
                          response.statusCode == 200,
                          let length = try localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                          length > 0, length <= maximumBytes else {
                        throw UpdateError.badDownload(destination.lastPathComponent)
                    }
                    try FileManager.default.moveItem(at: localURL, to: destination)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }.resume()
        }
    }
}
