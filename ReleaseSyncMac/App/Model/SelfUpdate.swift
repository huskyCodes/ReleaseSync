import AppKit
import Foundation
import Observation
import ReleaseSyncKit

/// Looks for newer versions of ReleaseSync itself in its own releases. Only a release with a file for the Mac counts; when there is none,
/// nothing is said. No token is needed. Getting the new version happens on the release page, in the browser.
@MainActor
@Observable
final class SelfUpdate {
    struct Offer: Equatable { let version: String; let page: URL }

    static let owner = "huskyCodes", repo = "ReleaseSync"
    static let projectPage = URL(string: "https://github.com/\(owner)/\(repo)")!
    nonisolated static var appVersion: String { (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0" }

    private(set) var offer: Offer?
    private(set) var status = ""
    private(set) var isChecking = false
    @ObservationIgnored private(set) var lastAsk = Date.distantPast
    /// When the releases themselves were last read.
    @ObservationIgnored private var lastLook = Date.distantPast
    @ObservationIgnored private var lastTag: String?
    private let current: String
    private let client: SourceClient
    /// The newest release's tag, from where GitHub's "latest release" page leads: an ordinary web request that costs nothing from the allowance.
    @ObservationIgnored var latestTag: () async -> String? = { await SelfUpdate.tagOfLatestPage() }

    init(client: SourceClient, current: String = SelfUpdate.appVersion) { self.client = client; self.current = current }

    /// `manual` (the person pressed the button) always asks; otherwise the releases are only read when there is a new one, or once a day.
    func check(manual: Bool, now: Date = Date()) async {
        guard !isChecking else { return }
        isChecking = true; lastAsk = now
        defer { isChecking = false }
        if !manual, now.timeIntervalSince(lastLook) < 86_400 {
            guard let tag = await latestTag(), tag != lastTag else { return }
        }
        do {
            let releases = try await client.releases(source: "github", owner: Self.owner, repo: Self.repo, etag: nil).releases
            lastLook = now
            lastTag = releases.first { !$0.prerelease }?.tag
            offer = Self.newest(in: releases, than: current)
            status = offer.map { "Version \($0.version) is available (you have \(current))." } ?? "You're on the latest version (\(current))."
        } catch { if manual { status = error.localizedDescription } }
    }

    /// The newest release with a Mac file that is newer than `current`. The version comes from the file's name when it has one: the same
    /// release also carries the Windows app, whose number may be ahead.
    static func newest(in releases: [ReleaseInfo], than current: String) -> Offer? {
        for r in releases where !r.prerelease && !r.draft {
            guard let file = r.assets.first(where: { $0.name.lowercased().contains("releasesync") && MacAssets.looksLikeMac([$0]) }) else { continue }
            let version = file.name.range(of: #"\d+(\.\d+)+"#, options: .regularExpression).map { String(file.name[$0]) } ?? r.tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            guard VersionUtil.isNewer(version, than: current) else { return nil }
            return Offer(version: version, page: projectPage.appendingPathComponent("releases/tag").appendingPathComponent(r.tag))
        }
        return nil
    }

    func openPage() { if let offer { NSWorkspace.shared.open(offer.page) } }

    private static func tagOfLatestPage() async -> String? {
        var r = URLRequest(url: projectPage.appendingPathComponent("releases/latest"))
        r.httpMethod = "HEAD"; r.timeoutInterval = 15
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, response) = try? await session.data(for: r), let url = response.url, url.path.contains("/releases/tag/") else { return nil }
        return url.lastPathComponent
    }

    #if DEBUG
    /// For the demo and pictures.
    func show(_ offer: Offer) { self.offer = offer; status = "Version \(offer.version) is available (you have \(current))." }
    #endif
}
