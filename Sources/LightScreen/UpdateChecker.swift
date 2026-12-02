import Combine
import Foundation

struct ReleaseInfo: Equatable {
    let version: String
    let notes: String
    let download: URL?
    let page: URL
}

enum UpdateResult: Equatable {
    case idle, checking, current
    case available(ReleaseInfo)
    case failed
}

@MainActor
final class UpdateChecker: ObservableObject {
    nonisolated static let installed =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.1"
    @Published private(set) var result = UpdateResult.idle

    func check(session: URLSession = .shared, installed: String = installed) async {
        guard result != .checking else { return }
        result = .checking
        do {
            var request = URLRequest(
                url: URL(string: "https://api.github.com/repos/AnthonyChenny/light-screen/releases/latest")!
            )
            request.timeoutInterval = 12
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("LightScreen/" + installed, forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            result = try Self.evaluate(data, installed: installed)
        } catch { result = .failed }
    }

    static func evaluate(_ data: Data, installed: String) throws -> UpdateResult {
        struct Release: Decodable {
            struct Asset: Decodable {
                let name: String
                let browser_download_url: URL
            }
            let tag_name: String
            let draft: Bool
            let prerelease: Bool
            let body: String?
            let html_url: URL
            let assets: [Asset]
        }
        func version(_ raw: String) throws -> [Int] {
            let tag = raw.hasPrefix("v") ? String(raw.dropFirst()) : raw
            let parts = tag.split(separator: ".", omittingEmptySubsequences: false)
            let numbers = parts.compactMap { Int($0) }
            guard numbers.count == parts.count, (1...3).contains(parts.count),
                numbers.allSatisfy({ $0 >= 0 })
            else {
                throw URLError(.cannotParseResponse)
            }
            return numbers + Array(repeating: 0, count: 3 - numbers.count)
        }
        func valid(_ url: URL) -> Bool {
            url.scheme == "https" && url.host == "github.com"
                && url.path.lowercased().hasPrefix("/anthonychenny/light-screen/releases/")
        }
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard !release.prerelease, !release.draft, valid(release.html_url) else {
            throw URLError(.cannotParseResponse)
        }
        guard try version(installed).lexicographicallyPrecedes(version(release.tag_name)) else {
            return .current
        }
        #if arch(arm64)
            let architecture = "arm64"
        #else
            let architecture = "x86_64"
        #endif
        let asset = release.assets.first {
            let name = $0.name.lowercased()
            return name.hasSuffix(".dmg") && (name.contains(architecture) || name.contains("universal"))
                && valid($0.browser_download_url)
        }
        return .available(
            ReleaseInfo(
                version: release.tag_name, notes: release.body ?? "", download: asset?.browser_download_url,
                page: release.html_url))
    }
}
