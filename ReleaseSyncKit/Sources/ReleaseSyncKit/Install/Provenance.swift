import Foundation

/// GitHub's record of where a release file was built, when the project publishes one (artifact attestations). Most projects don't, and that is
/// normal. The same rules as `Provenance` in the Windows app.
public struct Provenance: Equatable, Sendable {
    /// The record names another repository than the one the file was downloaded from.
    public var mismatch: Bool
    public var text: String
    public init(mismatch: Bool = false, text: String) { self.mismatch = mismatch; self.text = text }

    /// Reads GitHub's answer for a file's fingerprint (`GET /repos/{owner}/{repo}/attestations/sha256:…`); nil when there is no usable record.
    /// The lookup only covers this repository, so any record returned means one of its workflows vouched for the file. GitHub may include the
    /// signed record itself (it names the workflow) or only a link to it.
    public static func parse(_ body: String, owner: String, repo: String) -> Provenance? {
        guard let root = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any], let list = root["attestations"] as? [[String: Any]], !list.isEmpty else { return nil }
        var inlineRead = false
        for record in list {
            guard let envelope = (record["bundle"] as? [String: Any])?["dsseEnvelope"] as? [String: Any], let payload = envelope["payload"] as? String else { continue }
            inlineRead = true
            guard let data = Data(base64Encoded: payload), let statement = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let build = (statement["predicate"] as? [String: Any])?["buildDefinition"] as? [String: Any],
                  let workflow = (build["externalParameters"] as? [String: Any])?["workflow"] as? [String: Any], let address = workflow["repository"] as? String else { continue }
            let from = address.replacingOccurrences(of: "https://github.com/", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard from.caseInsensitiveCompare("\(owner)/\(repo)") == .orderedSame else {
                return Provenance(mismatch: true, text: "its build record says it was built from a different repository (\(from))")
            }
            let path = workflow["path"] as? String ?? ""
            return Provenance(text: "GitHub records it was built from \(from)" + (path.isEmpty ? "" : " by \(path)"))
        }
        return inlineRead ? nil : Provenance(text: "GitHub holds a signed build record for this file from \(owner)/\(repo)")
    }
}
