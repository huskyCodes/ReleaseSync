import Foundation

/// Changes a person can make to their library, applied to the document the way the Windows app records them: the app's `modifiedAt` moves
/// forward (so the change wins when devices merge) and a deletion leaves a tombstone (so other devices don't bring the item back).
/// Every function returns whether anything changed, so nothing is written when there was nothing to do.
public enum LibraryEdits {
    /// A time that is later than the old one even when this device's clock is behind, so the edit always wins the merge.
    static func stamp(_ now: Timestamp, after old: Timestamp) -> Timestamp { max(now, Timestamp(ticks: old.ticks + 1)) }

    private static func edit(_ key: String, in doc: inout SyncDoc, now: Timestamp, _ change: (inout SyncApp) -> Void) -> Bool {
        guard let i = doc.apps.firstIndex(where: { $0.key == key }) else { return false }
        var app = doc.apps[i]
        change(&app)
        guard app != doc.apps[i] else { return false }
        app.modifiedAt = stamp(now, after: doc.apps[i].modifiedAt)
        doc.apps[i] = app
        return true
    }

    public static func setFavorite(_ key: String, _ on: Bool, in doc: inout SyncDoc, now: Timestamp) -> Bool {
        edit(key, in: &doc, now: now) { $0.pinned = on }
    }

    public static func setHidden(_ key: String, _ on: Bool, in doc: inout SyncDoc, now: Timestamp) -> Bool {
        edit(key, in: &doc, now: now) { $0.hidden = on }
    }

    /// A blank note removes the note.
    public static func setNote(_ key: String, _ text: String, in doc: inout SyncDoc, now: Timestamp) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let note: String? = trimmed.isEmpty ? nil : trimmed
        return edit(key, in: &doc, now: now) { $0.note = note }
    }

    /// Puts the app in a group (made first if it doesn't exist yet); a blank name takes it out of its group.
    /// Without `addingGroup` the name isn't added to the person's own groups: that is for moving an app to one of the automatic types.
    public static func setGroup(_ key: String, _ name: String?, addingGroup: Bool = true, in doc: inout SyncDoc, now: Timestamp) -> Bool {
        let group = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard doc.apps.contains(where: { $0.key == key }) else { return false }
        if addingGroup, let group, !group.isEmpty { _ = addGroup(group, in: &doc, now: now) }
        let existing = group.flatMap { g in doc.customGroups.first { $0.caseInsensitiveCompare(g) == .orderedSame } }
        return edit(key, in: &doc, now: now) { $0.group = (group?.isEmpty ?? true) ? nil : existing ?? group }
    }

    /// Makes a group (nothing happens when one with that name, ignoring case, is already there).
    public static func addGroup(_ name: String, in doc: inout SyncDoc, now: Timestamp) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !doc.customGroups.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return false }
        doc.customGroups.append(name)
        doc.groupStamps[name] = now
        doc.tombstones[SyncMerger.groupKey(name)] = nil
        return true
    }

    /// Deletes a group; its apps stay, without a group.
    public static func removeGroup(_ name: String, in doc: inout SyncDoc, now: Timestamp) -> Bool {
        guard let existing = doc.customGroups.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return false }
        for app in doc.apps where app.group?.caseInsensitiveCompare(existing) == .orderedSame { _ = setGroup(app.key, nil, in: &doc, now: now) }
        doc.customGroups.removeAll { $0.caseInsensitiveCompare(existing) == .orderedSame }
        for k in doc.groupStamps.keys where k.caseInsensitiveCompare(existing) == .orderedSame { doc.groupStamps[k] = nil }
        doc.tombstones[SyncMerger.groupKey(existing)] = now
        return true
    }

    /// Takes an app out of the library for good; the tombstone stops other devices bringing it back.
    public static func removeApp(_ key: String, in doc: inout SyncDoc, now: Timestamp) -> Bool {
        guard doc.apps.contains(where: { $0.key == key }) else { return false }
        doc.apps.removeAll { $0.key == key }
        doc.tombstones[key] = now
        return true
    }

    public static func removeTryLater(_ key: String, in doc: inout SyncDoc, now: Timestamp) -> Bool {
        guard let item = doc.tryLater.first(where: { $0.key == key }) else { return false }
        doc.tryLater.removeAll { $0.key == key }
        doc.tombstones[SyncMerger.laterKey(item)] = now
        return true
    }

    // MARK: adding

    /// Adds a project to the library (nothing happens when it is already there). The project leaves Try later, and any earlier deletion of it is forgotten.
    public static func addApp(source: String, owner: String, repo: String, assetPattern: String? = nil, includePrereleases: Bool = false, in doc: inout SyncDoc, now: Timestamp) -> Bool {
        let key = SyncApp.makeKey(source: source, owner: owner, repo: repo)
        guard !owner.isEmpty, !repo.isEmpty, !doc.apps.contains(where: { $0.key == key }) else { return false }
        var app = SyncApp()
        app.key = key; app.source = source; app.owner = owner; app.repo = repo; app.assetPattern = assetPattern; app.includePrereleases = includePrereleases
        app.addedAt = now; app.modifiedAt = now
        doc.apps.append(app)
        doc.apps.sort { Array($0.key.utf16).lexicographicallyPrecedes(Array($1.key.utf16)) }
        doc.tombstones[key] = nil
        _ = removeTryLater(key, in: &doc, now: now)
        return true
    }

    /// Puts a project in the Try later list (nothing happens when it is already there or already in the library).
    public static func saveForLater(_ info: RepoInfo, in doc: inout SyncDoc, now: Timestamp) -> Bool {
        var item = TryLaterItem()
        item.source = info.source; item.owner = info.ownerLogin; item.repo = info.name; item.platform = "Mac"
        item.description = info.description; item.language = info.language; item.stars = info.stars
        item.avatarUrl = info.avatarUrl; item.topics = info.topics.isEmpty ? nil : info.topics; item.savedAt = now
        guard !item.owner.isEmpty, !item.repo.isEmpty, !doc.tryLater.contains(where: { $0.key == item.key }), !doc.apps.contains(where: { $0.key == item.key }) else { return false }
        doc.tryLater.insert(item, at: 0)
        doc.tombstones[SyncMerger.laterKey(item)] = nil
        return true
    }

    // MARK: options

    public static func setIgnoreUpdates(_ key: String, _ on: Bool, in doc: inout SyncDoc, now: Timestamp) -> Bool { edit(key, in: &doc, now: now) { $0.ignoreUpdates = on } }
    public static func setIncludePrereleases(_ key: String, _ on: Bool, in doc: inout SyncDoc, now: Timestamp) -> Bool { edit(key, in: &doc, now: now) { $0.includePrereleases = on } }
    public static func setTrustUnsigned(_ key: String, _ on: Bool, in doc: inout SyncDoc, now: Timestamp) -> Bool { edit(key, in: &doc, now: now) { $0.trustUnsigned = on } }
    /// Skip one version (nil: stop skipping).
    public static func setSkippedVersion(_ key: String, _ tag: String?, in doc: inout SyncDoc, now: Timestamp) -> Bool { edit(key, in: &doc, now: now) { $0.skippedVersion = tag } }
    /// Follow the project's source code instead of its releases, or go back. What was chosen for the old one (a skipped version, a preferred file) is dropped.
    public static func setTrackSource(_ key: String, _ on: Bool, in doc: inout SyncDoc, now: Timestamp) -> Bool {
        edit(key, in: &doc, now: now) { if $0.trackSource != on { $0.trackSource = on; $0.skippedVersion = nil; $0.assetPattern = nil } }
    }
    public static func setMode(_ key: String, _ mode: InstallMode, in doc: inout SyncDoc, now: Timestamp) -> Bool { edit(key, in: &doc, now: now) { $0.mode = mode } }
    /// Tags as one line, separated by commas (blank removes them).
    public static func setTags(_ key: String, _ text: String, in doc: inout SyncDoc, now: Timestamp) -> Bool {
        let tags = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: ", ")
        return edit(key, in: &doc, now: now) { $0.tags = tags.isEmpty ? nil : tags }
    }

    /// Gives a group another name; its apps move along. Nothing happens when the new name is blank or belongs to another group.
    public static func renameGroup(_ name: String, to newName: String, in doc: inout SyncDoc, now: Timestamp) -> Bool {
        let new = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, new != name, let old = doc.customGroups.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return false }
        let onlyCase = old.caseInsensitiveCompare(new) == .orderedSame
        if !onlyCase && doc.customGroups.contains(where: { $0.caseInsensitiveCompare(new) == .orderedSame }) { return false }
        let members = doc.apps.filter { $0.group?.caseInsensitiveCompare(old) == .orderedSame }.map(\.key)
        doc.customGroups = doc.customGroups.map { $0 == old ? new : $0 }
        doc.groupStamps[old] = nil
        doc.groupStamps[new] = now
        if !onlyCase { doc.tombstones[SyncMerger.groupKey(old)] = now }
        doc.tombstones[SyncMerger.groupKey(new)] = nil
        for key in members { _ = edit(key, in: &doc, now: now) { $0.group = new } }
        return true
    }

    /// Points an app at another repository (the project moved, or the wrong one was chosen), keeping its group, notes and options.
    /// Nothing happens when the new one is already in the library.
    public static func relinkApp(_ key: String, source: String, owner: String, repo: String, in doc: inout SyncDoc, now: Timestamp) -> Bool {
        let newKey = SyncApp.makeKey(source: source, owner: owner, repo: repo)
        guard newKey != key, !owner.isEmpty, !repo.isEmpty, let i = doc.apps.firstIndex(where: { $0.key == key }), !doc.apps.contains(where: { $0.key == newKey }) else { return false }
        var app = doc.apps[i]
        app.key = newKey; app.source = source; app.owner = owner; app.repo = repo
        app.skippedVersion = nil; app.assetPattern = nil
        app.addedAt = now; app.modifiedAt = stamp(now, after: app.modifiedAt)
        doc.apps[i] = app
        doc.apps.sort { Array($0.key.utf16).lexicographicallyPrecedes(Array($1.key.utf16)) }
        doc.tombstones[key] = now
        doc.tombstones[newKey] = nil
        _ = removeTryLater(newKey, in: &doc, now: now)
        return true
    }

    /// The note on a Try later item (blank removes it).
    public static func setTryLaterNote(_ key: String, _ text: String, in doc: inout SyncDoc, now: Timestamp) -> Bool {
        guard let i = doc.tryLater.firstIndex(where: { $0.key == key }) else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines), note = trimmed.isEmpty ? nil : trimmed
        guard doc.tryLater[i].note != note else { return false }
        let before = doc.tryLater[i].stamp
        doc.tryLater[i].note = note
        doc.tryLater[i].modifiedAt = stamp(now, after: before)
        return true
    }

    /// The download the person prefers, as a pattern (nil: pick automatically).
    public static func setAssetPattern(_ key: String, _ pattern: String?, in doc: inout SyncDoc, now: Timestamp) -> Bool { edit(key, in: &doc, now: now) { $0.assetPattern = pattern } }
    /// A name to show instead of the repository's (a blank name goes back to the repository's).
    public static func setDisplayName(_ key: String, _ name: String?, in doc: inout SyncDoc, now: Timestamp) -> Bool {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return edit(key, in: &doc, now: now) { $0.displayName = (trimmed?.isEmpty ?? true) ? nil : trimmed }
    }
    public static func setAutoUpdate(_ key: String, _ on: Bool, in doc: inout SyncDoc, now: Timestamp) -> Bool { edit(key, in: &doc, now: now) { $0.autoUpdate = on } }
}
