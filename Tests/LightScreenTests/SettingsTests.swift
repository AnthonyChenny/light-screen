import Foundation
import Testing

@testable import LightScreen

@MainActor
struct SettingsTests {
    @Test func guideResumesAfterCloseAndRestartsAfterFinishing() throws {
        let id = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let first = GuideSession(defaults: defaults)
        first.page = 3
        #expect(GuideSession(defaults: defaults).page == 3)
        let restarted = GuideSession(defaults: defaults, restart: true)
        #expect(restarted.page == 0)
        restarted.page = 4
        restarted.finish()
        #expect(GuideSession(defaults: defaults).page == 0)
    }

    @Test func updateChecksUseNumericVersionsAndAnArchitectureMatchedDMG() throws {
        let release = Data(
            #"{"tag_name":"v0.10.0","draft":false,"prerelease":false,"body":"版本说明","html_url":"https://github.com/AnthonyChenny/light-screen/releases/tag/v0.10.0","assets":[{"name":"light-screen-universal.dmg","browser_download_url":"https://github.com/AnthonyChenny/light-screen/releases/download/v0.10.0/light-screen-universal.dmg"}]}"#
                .utf8)
        guard case .available(let value) = try UpdateChecker.evaluate(release, installed: "0.2.0")
        else {
            Issue.record("应显示可用更新")
            return
        }
        #expect(value.download?.pathExtension == "dmg")
        #expect(try UpdateChecker.evaluate(release, installed: "0.10.0") == .current)
        #expect(try UpdateChecker.evaluate(release, installed: "1.0") == .current)
        #expect(throws: (any Error).self) {
            try UpdateChecker.evaluate(Data("{}".utf8), installed: "0.2.0")
        }
    }

    @Test func offlineUpdateCheckCanBeRetried() async {
        final class Offline: URLProtocol, @unchecked Sendable {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            }
            override func stopLoading() {}
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Offline.self]
        let session = URLSession(configuration: config)
        let checker = UpdateChecker()
        await checker.check(session: session)
        #expect(checker.result == .failed)
        await checker.check(session: session)
        #expect(checker.result == .failed)
    }

    @Test func versionOneSavedStateLoadsWithoutNewSettings() throws {
        let json =
            #"{"version":1,"autoTile":false,"followDisplays":false,"remember":true,"workspaces":[],"bindings":{},"rules":{"builtin":{"kind":"rows","limit":4}},"displayRoles":{},"memories":{},"excluded":["sample.app"]}"#
        let s = try JSONDecoder().decode(DeskState.self, from: Data(json.utf8))
        #expect(s.rules["builtin"]?.kind == .rows && s.excluded.contains("sample.app"))
        #expect(s.commandKeys == nil && s.mutedSizeAlerts == nil && !s.autoTile && s.remember)
    }
}
