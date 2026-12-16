import Foundation

/// What VirusTotal says about a file (only its fingerprint is ever sent, never the file).
public struct VirusTotalResult: Equatable, Sendable {
    public var malicious = 0, suspicious = 0, total = 0
    /// Plain words when there is nothing to count ("never seen before", "your key was rejected"…).
    public var note: String?
    public init(malicious: Int = 0, suspicious: Int = 0, total: Int = 0, note: String? = nil) { self.malicious = malicious; self.suspicious = suspicious; self.total = total; self.note = note }

    /// Any engine flagging the file counts.
    public var flagged: Bool { malicious + suspicious > 0 }

    /// Reads VirusTotal's answer for a file's hash (`GET /api/v3/files/<sha256>`): the status code and the JSON body.
    public static func parse(status: Int, body: String) -> VirusTotalResult {
        switch status {
        case 404: return VirusTotalResult(note: "never seen before (that's common for new releases)")
        case 401, 403: return VirusTotalResult(note: "your API key was rejected")
        case 429: return VirusTotalResult(note: "daily or per-minute limit reached")
        case 200..<300: break
        default: return VirusTotalResult(note: "unavailable right now")
        }
        guard let data = body.data(using: .utf8), let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let attributes = (root["data"] as? [String: Any])?["attributes"] as? [String: Any], let stats = attributes["last_analysis_stats"] as? [String: Any] else {
            return VirusTotalResult(note: "unavailable right now")
        }
        func n(_ k: String) -> Int { (stats[k] as? Int) ?? 0 }
        var r = VirusTotalResult(malicious: n("malicious"), suspicious: n("suspicious"), total: n("malicious") + n("suspicious") + n("harmless") + n("undetected"))
        if r.total == 0 { r.note = "no results yet" }
        return r
    }
}

/// What macOS says about a downloaded app's signature and whether Gatekeeper would let it open. The platform runs `codesign` and `spctl`;
/// this reads their answers, and decides what ReleaseSync does about them (the Mac counterpart of the Windows `Verifier` rules).
public struct Assessment: Equatable, Sendable {
    public enum Signature: Equatable, Sendable { case signed, unsigned, invalid
        /// The person turned the checks off.
        case notChecked
    }
    /// What was downloaded: an app, an installer package, or a project's source code (which nobody signs).
    public enum Subject: Equatable, Sendable { case app, package, source }

    public var signature: Signature
    /// Gatekeeper would open it without a warning (a Developer ID signature that Apple has notarized, or an App Store app).
    public var gatekeeperAccepts: Bool
    public var notarized: Bool
    /// Who signed it, as macOS reports it ("Developer ID Application: Example Ltd (ABCDE12345)").
    public var signer: String?
    /// The download's SHA-256 matched what the project published (nil: the project published none).
    public var checksumMatched: Bool?
    /// VirusTotal's opinion, when that check is switched on.
    public var virusTotal: VirusTotalResult?
    /// Who published the checksum: "GitHub", or the name of the checksum file.
    public var checksumSource: String?
    /// GitHub's record of where the file was built, when there is one.
    public var provenance: Provenance?
    /// The copy on this Mac was signed by one developer and this one isn't by the same.
    public var differentSigner = false
    public var subject = Subject.app

    public init(signature: Signature, gatekeeperAccepts: Bool, notarized: Bool, signer: String? = nil, checksumMatched: Bool? = nil, virusTotal: VirusTotalResult? = nil) {
        self.signature = signature; self.gatekeeperAccepts = gatekeeperAccepts; self.notarized = notarized; self.signer = signer; self.checksumMatched = checksumMatched; self.virusTotal = virusTotal
    }

    /// `codesign --verify --deep --strict`: exit status 0 means the signature is intact.
    public static func signature(exitStatus: Int32, message: String) -> Signature {
        if exitStatus == 0 { return .signed }
        return message.lowercased().contains("not signed at all") ? .unsigned : .invalid
    }

    /// `spctl --assess --type execute --verbose=4`: "accepted" with "source=Notarized Developer ID" or "source=Mac App Store", plus an
    /// "origin=" line naming the signer; otherwise "rejected".
    public static func gatekeeper(exitStatus: Int32, output: String) -> (accepts: Bool, notarized: Bool, signer: String?) {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        func value(_ key: String) -> String? { lines.first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)).trimmingCharacters(in: .whitespaces) } }
        let source = value("source") ?? ""
        let accepted = exitStatus == 0 && lines.contains { $0.contains(": accepted") }
        let notarized = accepted && source.lowercased().contains("notarized")
        return (accepted, notarized, value("origin"))
    }

    /// Who signed an app, from `codesign -dv --verbose=2`: the first "Authority=" line (the developer's certificate), with the team id when there is one.
    public static func signer(fromCodesignDisplay text: String) -> String? {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard let authority = lines.first(where: { $0.hasPrefix("Authority=") }).map({ String($0.dropFirst(10)).trimmingCharacters(in: .whitespaces) }), !authority.isEmpty else { return nil }
        let team = lines.first { $0.hasPrefix("TeamIdentifier=") }.map { String($0.dropFirst(15)).trimmingCharacters(in: .whitespaces) }
        if let team, !team.isEmpty, team != "not set", !authority.contains(team) { return authority + " (" + team + ")" }
        return authority
    }

    /// `pkgutil --check-signature`: whether an installer package is signed, whether the signature holds, and by whom (the first certificate listed).
    public static func package(exitStatus: Int32, output: String) -> (signature: Signature, signer: String?) {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let status = lines.first { $0.hasPrefix("Status:") }?.lowercased() ?? ""
        let signer = lines.first { $0.hasPrefix("1. ") }.map { String($0.dropFirst(3)) }
        if status.contains("invalid") { return (.invalid, signer) }
        if status.contains("no signature") || (exitStatus != 0 && signer == nil) { return (.unsigned, nil) }
        return (.signed, signer)
    }

    /// The developer's team, from `codesign -dv`; nil when it has none (unsigned, or signed only for the Mac it was built on).
    public static func team(fromCodesignDisplay text: String) -> String? {
        text.split(whereSeparator: \.isNewline).first { $0.hasPrefix("TeamIdentifier=") }.map { $0.dropFirst(15).trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty || $0 == "not set" ? nil : $0 }
    }

    /// Outcomes, worst first.
    public enum Verdict: Equatable, Sendable {
        /// Stop and delete the download: the checksum doesn't match, or the signature is broken.
        case blocked(String)
        /// Ask the person first: not signed, or macOS wouldn't open it without a warning.
        case confirm([String])
        case ok
    }

    /// `trustUnsigned` is the person's "don't ask again for this app", which covers the unsigned case only, never a mismatch or a broken signature.
    public func verdict(trustUnsigned: Bool) -> Verdict {
        if checksumMatched == false { return .blocked("The download's checksum doesn't match the one the project published, so ReleaseSync deleted it. Try again; if it keeps happening, don't install it.") }
        if signature == .invalid { return .blocked("The \(subject == .package ? "package" : "app")'s signature is invalid: it was changed after it was signed. ReleaseSync stopped and deleted it.") }
        var findings = seriousFindings
        if !trustUnsigned, subject != .source, signature != .notChecked {
            if signature == .unsigned { findings.append(subject == .package ? "the package isn't signed by a developer" : "it isn't signed by a developer") }
            else if !gatekeeperAccepts { findings.append("macOS can't confirm it is safe (it isn't notarized by Apple)") }
            if findings.count > seriousFindings.count && checksumMatched == nil { findings.append("the project publishes no checksum to compare against") }
        }
        return findings.isEmpty ? .ok : .confirm(findings)
    }

    /// What always asks, whatever the person said about this app before.
    public var seriousFindings: [String] {
        var findings: [String] = []
        if let vt = virusTotal, vt.flagged { findings.append("\(vt.malicious + vt.suspicious) of \(vt.total) antivirus engines on VirusTotal flag this file") }
        if let p = provenance, p.mismatch { findings.append(p.text) }
        if differentSigner { findings.append("it isn't signed by the same developer as the copy on this Mac") }
        return findings
    }

    /// One line for the activity log and the app's details.
    public var summary: String {
        var parts: [String] = []
        if subject == .source { parts.append("source code") }
        else {
            switch signature {
            case .signed: parts.append(notarized ? "signed and notarized" + (signer.map { " (\($0))" } ?? "") : (gatekeeperAccepts ? "signed" : "signed, not notarized"))
            case .unsigned: parts.append("not signed")
            case .invalid: parts.append("INVALID SIGNATURE")
            case .notChecked: parts.append("not checked, because checking downloads is turned off")
            }
        }
        if let m = checksumMatched { parts.append(m ? "checksum verified" + (checksumSource.map { " (\($0))" } ?? "") : "CHECKSUM MISMATCH") }
        else if signature != .notChecked { parts.append("no checksum published") }
        if let p = provenance { parts.append(p.mismatch ? p.text : "build provenance: " + p.text) }
        if let vt = virusTotal { parts.append(vt.total > 0 ? "VirusTotal: \(vt.malicious + vt.suspicious) of \(vt.total) flag it" : "VirusTotal: \(vt.note ?? "no result")") }
        return parts.joined(separator: ", ")
    }
}
