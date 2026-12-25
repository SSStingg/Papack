import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import CryptoKit

// MARK: - Filesystem helpers (nonisolated, safe off main actor)

enum FS {
    static func isSymlink(_ path: String) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
    }
    static func linkTarget(_ path: String) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: path)
    }
    // MARK: Sandbox containers (macOS 27 integrity, verified 2026-12-20)
    // A whole-container symlink (~/Library/Containers/<id> -> external)
    // fails containermanagerd integrity: "deny file-read-data
    // .../.com.apple.containermanagerd.metadata.plist", app exits
    // instantly. Data/ symlink fails INVALID_DATA_SUBDIR, and
    // Data/Documents symlink fails "Documents is not a directory".
    // What DOES launch: container + Data + standard subdirs stay real
    // local skeleton, only the CHILDREN of those subdirs are symlinks
    // to the external copy. Group Containers: same child-level rule.
    static func containerKind(forPath path: String) -> String? {
        if path.contains("/Library/Group Containers/") { return "GroupContainers" }
        if path.contains("/Library/Containers/") { return "Containers" }
        return nil
    }
    static func containerRelDirs(kind: String, root: String) -> [String] {
        if kind == "GroupContainers" { return [""] }
        var dirs = ["Data/Documents", "Data/Library/Application Support",
                    "Data/Library/Caches", "Data/Library/Logs",
                    "Data/Library/HTTPStorages", "Data/Library/WebKit",
                    "Data/Library/Saved Application State"]
        let fm = FileManager.default
        func addReal(_ base: String, exclude: Set<String>) {
            for e in (try? fm.contentsOfDirectory(atPath: root + "/" + base)) ?? []
            where !exclude.contains(e) && !e.hasPrefix(".") {
                let path = root + "/" + base + "/" + e
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: path, isDirectory: &isDir),
                   isDir.boolValue, !isSymlink(path) {
                    let rel = base + "/" + e
                    if !dirs.contains(rel) { dirs.append(rel) }
                }
            }
        }
        addReal("Data", exclude: ["Library", "SystemData", "tmp"])
        addReal("Data/Library", exclude: ["Preferences",
                "Application Scripts", "Keychains"])
        return dirs.filter { exists(root + "/" + $0) && !isSymlink(root + "/" + $0) }
    }
    /// External target of a migrated container, whole-link (legacy) or
    /// skeleton+child-links (current). Nil = not migrated.
    static func containerMigratedTarget(kind: String, path: String) -> String? {
        if let t = linkTarget(path) { return t }
        let fm = FileManager.default
        for rel in containerRelDirs(kind: kind, root: path) {
            let dir = rel.isEmpty ? path : path + "/" + rel
            for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                // Metadata / .DS_Store links are never migration
                // evidence: a legacy metadata symlink left behind
                // after restore (external copy already cleaned)
                // otherwise resurrects a stale migration record
                // on every scan (2026-12-25 汽水音乐 Group).
                if e == ".com.apple.containermanagerd.metadata.plist"
                    || e == ".DS_Store" { continue }
                guard let t = linkTarget(dir + "/" + e),
                      t.hasPrefix("/Volumes/") else { continue }
                let suffix = rel.isEmpty ? "/" + e : "/" + rel + "/" + e
                if t.hasSuffix(suffix) {
                    return String(t.dropLast(suffix.count))
                }
            }
        }
        return nil
    }
    /// Replace local children of the standard subdirs with symlinks to
    /// the verified external copy. Skeleton (container/Data/Documents/
    /// Application Support/Caches/Logs dirs, metadata, Preferences)
    /// stays real and local. Local children removed here are copies
    /// already verified in dest (migrate / skeleton rebuild), or the
    /// older side in a resolved double (reconcile).
    @discardableResult
    static func containerLinkChildren(kind: String, src: String, dest: String) -> Bool {
        let fm = FileManager.default
        var ok = true
        for rel in containerRelDirs(kind: kind, root: dest) {
            let sdir = rel.isEmpty ? src : src + "/" + rel
            let ddir = rel.isEmpty ? dest : dest + "/" + rel
            try? fm.createDirectory(atPath: sdir, withIntermediateDirectories: true)
            for e in (try? fm.contentsOfDirectory(atPath: ddir)) ?? [] {
                // Preferences at container root level (Group
                // Containers) are settings: never link them, same
                // rule as containerMergeLocalChildren.
                if rel.isEmpty && e == "Preferences" { continue }
                // Container metadata is system-owned and stays a
                // real local file: linking it out left a broken
                // symlink behind on restore (merge/restore skip
                // it), which scans then read as migration
                // evidence. A legacy local metadata symlink is
                // removed so containermanagerd rebuilds the real
                // file; the external copy is never linked in.
                if e == ".com.apple.containermanagerd.metadata.plist"
                    || e == ".DS_Store" {
                    let schild = sdir + "/" + e
                    if isSymlink(schild), !removeItem(schild) {
                        ok = false
                    }
                    continue
                }
                let dchild = ddir + "/" + e
                if isSymlink(dchild) { continue }  // skeleton link, stays local
                let schild = sdir + "/" + e
                if linkTarget(schild) == dchild { continue }
                // Never delete the local child before the link
                // exists: move it to a unique sibling backup first,
                // create the link, only then delete the backup. If
                // link creation fails, move the original back
                // exactly, so a failure leaves the pre-state intact
                // instead of a missing child.
                var backup: String? = nil
                if exists(schild) || isSymlink(schild) {
                    let tmp = schild + ".papack-linking-"
                        + String(UUID().uuidString.prefix(8))
                    guard (try? fm.moveItem(atPath: schild, toPath: tmp)) != nil
                    else { ok = false; continue }
                    backup = tmp
                }
                if (try? fm.createSymbolicLink(atPath: schild,
                        withDestinationPath: dchild)) == nil {
                    ok = false
                    if let backup {
                        if exists(schild) || isSymlink(schild) {
                            _ = removeItem(schild)  // partial link
                        }
                        // If even the move back fails, the original
                        // stays at the backup path, not deleted.
                        _ = try? fm.moveItem(atPath: backup, toPath: schild)
                    }
                } else if let backup, !removeItem(backup) {
                    // Link is in place but the local duplicate could
                    // not be removed: report failure, do not claim
                    // local keeps nothing but the skeleton.
                    ok = false
                }
            }
        }
        return ok
    }

    /// Merge a local data tree INTO the external copy, complete, as
    /// one: local-only files are copied out, external-only files stay,
    /// same-name files keep the NEWER one (older side to Trash,
    /// recoverable), identical files are left alone. Never fails on a
    /// same-name conflict — newer wins is the resolution, not an
    /// error. Returns false only on a real copy/trash failure; the
    /// local tree is never deleted here, so a failure leaves local
    /// data intact and the merge can simply be retried (idempotent).
    /// Caller removes the local tree + restores the link only after
    /// this returns true, so local keeps nothing once merged.
    @discardableResult
    static func mergeLocalIntoExternal(local: String, ext: String) -> Bool {
        let fm = FileManager.default
        let name = (local as NSString).lastPathComponent
        if name == ".DS_Store"
            || name == ".com.apple.containermanagerd.metadata.plist" {
            return true
        }
        // Local symlink (already pointing out, or a skeleton link):
        // nothing local to merge. Recreate on the external side only
        // if it is missing there.
        if let t = linkTarget(local) {
            if t == ext || exists(ext) || isSymlink(ext) { return true }
            return (try? fm.createSymbolicLink(
                atPath: ext, withDestinationPath: t)) != nil
        }
        if !exists(local) { return true }
        if !exists(ext) && !isSymlink(ext) {
            try? fm.createDirectory(
                atPath: (ext as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            return dittoCopy(from: local, to: ext).0
        }
        var lDir: ObjCBool = false, eDir: ObjCBool = false
        _ = fm.fileExists(atPath: local, isDirectory: &lDir)
        _ = fm.fileExists(atPath: ext, isDirectory: &eDir)
        if lDir.boolValue && eDir.boolValue && !isSymlink(ext) {
            var ok = true
            for e in (try? fm.contentsOfDirectory(atPath: local)) ?? [] {
                if !mergeLocalIntoExternal(local: local + "/" + e,
                                           ext: ext + "/" + e) {
                    ok = false
                }
            }
            return ok
        }
        if !lDir.boolValue && !eDir.boolValue && !isSymlink(ext) {
            let la = try? fm.attributesOfItem(atPath: local)
            let ea = try? fm.attributesOfItem(atPath: ext)
            let lSize = (la?[.size] as? NSNumber)?.int64Value ?? -1
            let eSize = (ea?[.size] as? NSNumber)?.int64Value ?? -2
            let lDate = la?[.modificationDate] as? Date ?? .distantPast
            let eDate = ea?[.modificationDate] as? Date ?? .distantPast
            // Same size is NOT proof of same content: two different
            // files can share size and mtime. Hash before calling
            // them identical, or one side is silently lost.
            if lSize == eSize, lSize >= 0,
               let lh = sha256(ofFile: local), let eh = sha256(ofFile: ext) {
                if lh == eh { return true }
                // Different content: clearly-newer external wins;
                // equal/near-equal mtime is ambiguous, so the local
                // copy wins and the external one goes to Trash
                // (recoverable) instead of being kept by default.
                if eDate.timeIntervalSince(lDate) > 2 {
                    // External wins: loser local file to Trash
                    // (recoverable), never silently dropped for the
                    // caller to delete with the local tree.
                    return trashItem(local).0
                }
            } else if eDate >= lDate {
                // External wins (different size, or hash unreadable
                // so identity unproven): loser local to Trash.
                // Hash-identical above is the only silent keep.
                return trashItem(local).0
            }
            // Local newer wins: older external file to Trash first
            // (recoverable), then copy the winner in. If the copy
            // fails the local winner is still intact for a retry.
            guard trashItem(ext).0 else { return false }
            return dittoCopy(from: local, to: ext).0
        }
        // Type mismatch (file vs folder, or external is a link):
        // newer side wins whole, loser to Trash, never a failure
        // just for the conflict itself.
        let lDate = newestMtime(local) ?? .distantPast
        let eDate = newestMtime(ext) ?? .distantPast
        if eDate >= lDate && !isSymlink(ext) {
            // External wins whole: loser local tree to Trash
            // (recoverable) instead of leaving it for the caller
            // to delete unrecoverably with the local tree.
            return trashItem(local).0
        }
        guard trashItem(ext).0 else { return false }
        return dittoCopy(from: local, to: ext).0
    }
    /// Container form of the merge: every real local child of the
    /// standard subdirs (data the update/app wrote back locally)
    /// merges into the external child of the same name. Skeleton
    /// dirs, metadata and Preferences stay local and are not merged
    /// (settings never move). Child symlinks already point out and
    /// are skipped. After a true return, containerLinkChildren can
    /// replace every local child with a link: local keeps nothing
    /// but the skeleton.
    @discardableResult
    static func containerMergeLocalChildren(kind: String, src: String,
                                            dest: String) -> Bool {
        let fm = FileManager.default
        var rels = containerRelDirs(kind: kind, root: dest)
        for rel in containerRelDirs(kind: kind, root: src)
        where !rels.contains(rel) {
            rels.append(rel)
        }
        var ok = true
        for rel in rels {
            let sdir = rel.isEmpty ? src : src + "/" + rel
            let ddir = rel.isEmpty ? dest : dest + "/" + rel
            for e in (try? fm.contentsOfDirectory(atPath: sdir)) ?? [] {
                if e == ".com.apple.containermanagerd.metadata.plist"
                    || e == ".DS_Store" { continue }
                // Preferences at container root level (Group
                // Containers) are settings: never move/merge them.
                if rel.isEmpty && e == "Preferences" { continue }
                let schild = sdir + "/" + e
                if isSymlink(schild) { continue }
                try? fm.createDirectory(atPath: ddir,
                                        withIntermediateDirectories: true)
                if !mergeLocalIntoExternal(local: schild,
                                           ext: ddir + "/" + e) {
                    ok = false
                }
            }
        }
        return ok
    }
    /// True when a migrated container still holds real local children
    /// beside the child links (new data written locally after an
    /// update topped part of the skeleton): those must merge out so
    /// local keeps nothing but the skeleton.
    static func containerHasLocalChildren(kind: String, src: String,
                                          dest: String) -> Bool {
        let fm = FileManager.default
        var rels = containerRelDirs(kind: kind, root: dest)
        for rel in containerRelDirs(kind: kind, root: src)
        where !rels.contains(rel) {
            rels.append(rel)
        }
        for rel in rels {
            let sdir = rel.isEmpty ? src : src + "/" + rel
            for e in (try? fm.contentsOfDirectory(atPath: sdir)) ?? [] {
                if e == ".com.apple.containermanagerd.metadata.plist"
                    || e == ".DS_Store" { continue }
                // Residue of an interrupted containerLinkChildren run:
                // the moved-out local child parked next to its link.
                // It is real data in a parking spot, not a live local
                // child — counting it made every scan report the
                // container as "still has local data" forever.
                if e.contains(".papack-linking-") { continue }
                if rel.isEmpty && e == "Preferences" { continue }
                if !isSymlink(sdir + "/" + e) { return true }
            }
        }
        return false
    }
    /// True when a container tree holds real data children (not
    /// just the standard skeleton dirs and their system symlinks).
    /// An empty skeleton container (e.g. a share-extension container
    /// never written to) has NO child links after migration, so
    /// containerMigratedTarget is nil and hasRealData counts the
    /// skeleton symlinks (Desktop/Downloads/...) as data: health
    /// checks then reported a "double" and "merged" it on EVERY
    /// launch/repair (2026-12-20 WorkBuddy WechatShare container).
    static func containerHasRealChildren(kind: String, root: String) -> Bool {
        containerHasLocalChildren(kind: kind, src: root, dest: root)
    }
    static func containerEmptySkeleton(kind: String, src: String,
                                       dest: String) -> Bool {
        !containerHasRealChildren(kind: kind, root: src)
            && !containerHasRealChildren(kind: kind, root: dest)
    }
    /// Reverse of containerLinkChildren: child links become real local
    /// copies again. Idempotent / resumable merge, never a hard
    /// conflict: a child already copied back by an earlier partial
    /// restore, or recreated locally by the app while migrated
    /// (HTTPStorages, CrashReporter, new Documents), must not wedge
    /// every retry forever (2026-12-20 Draw Things: local newer
    /// httpstorages wal beside the external copy failed the whole
    /// restore, external retained, and each retry then conflicted
    /// with the children the first attempt had already copied back).
    /// Rules per child, recursively for directories:
    /// - external symlink (skeleton link): local side wins, untouched;
    /// - local symlink: remove the link only, copy external in;
    /// - local missing: copy external in;
    /// - both real files: identical or local newer/equal keeps local
    ///   (live runtime files), external newer trashes the older local
    ///   file (recoverable) and copies external in;
    /// - type mismatch: local side to Trash, copy external in;
    /// - local-only children are never touched.
    /// Preferences / Saved Application State merge the same way so an
    /// external-newer copy is not lost when the external tree is
    /// cleaned; metadata and .DS_Store are system-owned, skipped.
    /// FS helpers run off the main actor, so every mutable static
    /// below is guarded by this lock.
    private static let containerRestoreLock = NSLock()
    private static var _lastContainerRestoreError = ""
    static var lastContainerRestoreError: String {
        get {
            containerRestoreLock.lock()
            defer { containerRestoreLock.unlock() }
            return _lastContainerRestoreError
        }
        set {
            containerRestoreLock.lock()
            defer { containerRestoreLock.unlock() }
            _lastContainerRestoreError = newValue
        }
    }
    /// Journal of one container restore, for whole-operation rollback:
    /// every child the merge touched, how to put it back exactly.
    /// "link" was a symlink to external (now a local copy),
    /// "copied" did not exist locally, "createdLink" skeleton link
    /// created, "kept" local real file kept untouched (identical or
    /// newer runtime copy), "replaced" older local file backed up
    /// then replaced by the external copy, "createdDir" skeleton
    /// directory created. Backups live in Application Support staging.
    /// The journal is also appended line by line (JSONL) to
    /// Application Support/Papack/journal/ as the restore runs, so
    /// killing the process mid-restore or before commit/rollback
    /// does not lose the only record of the pre-restore state: the
    /// next rollback/clear reads it back from disk.
    struct ContainerRestoreEntry: Codable {
        let local: String; let ext: String
        let action: String; let backup: String
        // Original symlink destination for "link" entries: rollback
        // must restore the link exactly as it was, which may not
        // equal ext (relative link, or pointing at a former volume).
        var linkTarget: String = ""
    }
    private struct ContainerRestoreJournalHeader: Codable {
        let src: String; let kind: String
        let dest: String; let backupRoot: String
    }
    private static var containerRestoreJournals: [String: [ContainerRestoreEntry]] = [:]
    private static var containerRestoreBackupRoots: [String: String] = [:]
    private static var containerRestoreJournalFiles: [String: String] = [:]
    private static var containerRestoreJournalsLoaded = false
    private static var containerRestoreJournalDir: String {
        NSHomeDirectory() + "/Library/Application Support/Papack/journal"
    }
    private static func containerRestoreJournalFile(backupRoot: String) -> String {
        containerRestoreJournalDir + "/"
            + (backupRoot as NSString).lastPathComponent + ".jsonl"
    }
    /// Create the journal file with its header line. Best-effort:
    /// if the journal cannot be written the in-memory journal
    /// still covers rollback within this process.
    private static func writeContainerRestoreJournalHeader(
        file: String, header: ContainerRestoreJournalHeader) -> Bool {
        guard let data = try? JSONEncoder().encode(header) else { return false }
        try? FileManager.default.createDirectory(
            atPath: containerRestoreJournalDir, withIntermediateDirectories: true)
        containerRestoreLock.lock()
        defer { containerRestoreLock.unlock() }
        return FileManager.default.createFile(
            atPath: file, contents: data + Data("\n".utf8))
    }
    /// Append one entry to the persisted journal. Returns false on
    /// any failure instead of swallowing it: the in-memory journal
    /// still covers rollback in this process, but a killed process
    /// would lose the record, so the caller must surface it.
    @discardableResult
    private static func appendContainerRestoreJournalEntry(
        file: String, entry: ContainerRestoreEntry) -> Bool {
        guard let data = try? JSONEncoder().encode(entry) else { return false }
        containerRestoreLock.lock()
        defer { containerRestoreLock.unlock() }
        guard let fh = FileHandle(forWritingAtPath: file) else { return false }
        do {
            _ = try fh.seekToEnd()
            try fh.write(contentsOf: data + Data("\n".utf8))
            try fh.close()
            return true
        } catch {
            try? fh.close()
            return false
        }
    }
    private static func readContainerRestoreJournalHeader(
        file: String) -> ContainerRestoreJournalHeader? {
        guard let fh = FileHandle(forReadingAtPath: file) else { return nil }
        defer { try? fh.close() }
        guard let chunk = try? fh.read(upToCount: 65536), !chunk.isEmpty
        else { return nil }
        let line = chunk.split(separator: UInt8(ascii: "\n")).first ?? chunk[...]
        return try? JSONDecoder().decode(
            ContainerRestoreJournalHeader.self, from: Data(line))
    }
    /// Read persisted journals back into memory, once. Caller must
    /// hold containerRestoreLock. A torn last line (killed
    /// mid-append) is skipped, never fatal. In-memory journals
    /// win over disk: a journal whose file could not be written
    /// must not be wiped by the load.
    private static func loadContainerRestoreJournalsLocked() {
        if containerRestoreJournalsLoaded { return }
        containerRestoreJournalsLoaded = true
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(
            atPath: containerRestoreJournalDir)) ?? [])
            .filter { $0.hasSuffix(".jsonl") }
            .map { containerRestoreJournalDir + "/" + $0 }
            .sorted {
                let da = (try? fm.attributesOfItem(atPath: $0))?[
                    .modificationDate] as? Date ?? .distantPast
                let db = (try? fm.attributesOfItem(atPath: $1))?[
                    .modificationDate] as? Date ?? .distantPast
                return da < db  // newest last, wins per src below
            }
        var disk: [String: ([ContainerRestoreEntry], String, String)] = [:]
        for file in files {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
                  let text = String(data: data, encoding: .utf8)
            else { continue }
            let lines = text.split(separator: "\n")
            guard let first = lines.first,
                  let header = try? JSONDecoder().decode(
                      ContainerRestoreJournalHeader.self,
                      from: Data(first.utf8))
            else { continue }
            let entries = lines.dropFirst().compactMap {
                try? JSONDecoder().decode(
                    ContainerRestoreEntry.self, from: Data($0.utf8))
            }
            disk[header.src] = (entries, header.backupRoot, file)
        }
        for (src, journal) in disk where containerRestoreJournals[src] == nil {
            containerRestoreJournals[src] = journal.0
            containerRestoreBackupRoots[src] = journal.1
            containerRestoreJournalFiles[src] = journal.2
        }
    }
    private static func storeContainerRestoreJournal(
        src: String, journal: [ContainerRestoreEntry],
        backupRoot: String, journalFile: String) {
        containerRestoreLock.lock()
        containerRestoreJournals[src] = journal
        containerRestoreBackupRoots[src] = backupRoot
        containerRestoreJournalFiles[src] = journalFile
        containerRestoreLock.unlock()
        // Commit point: flush the journal file once, so a power
        // loss after a completed restore still leaves it readable.
        if let fh = FileHandle(forWritingAtPath: journalFile) {
            try? fh.synchronize()
            try? fh.close()
        }
    }
    static func clearContainerRestoreJournal(_ src: String) {
        containerRestoreLock.lock()
        loadContainerRestoreJournalsLocked()
        var roots = Set<String>()
        var files = Set<String>()
        if let root = containerRestoreBackupRoots[src] { roots.insert(root) }
        if let file = containerRestoreJournalFiles[src] { files.insert(file) }
        // Sweep every persisted journal for this src, including
        // stale ones from a killed earlier process, so a cleared
        // journal can never resurrect on the next load.
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(
            atPath: containerRestoreJournalDir)) ?? []
        where name.hasSuffix(".jsonl") {
            let file = containerRestoreJournalDir + "/" + name
            if let header = readContainerRestoreJournalHeader(file: file),
               header.src == src {
                files.insert(file)
                roots.insert(header.backupRoot)
            }
        }
        containerRestoreJournals[src] = nil
        containerRestoreBackupRoots[src] = nil
        containerRestoreJournalFiles[src] = nil
        containerRestoreLock.unlock()
        // backupRoot comes from the persisted header: only ever
        // delete Papack's own staging roots, never a path a
        // tampered journal file claims.
        let stagingPrefix = NSHomeDirectory()
            + "/Library/Application Support/Papack/tx-journal-"
        for root in roots where standardized(root).hasPrefix(stagingPrefix) {
            _ = removeItem(root)
        }
        for file in files { _ = removeItem(file) }
    }
    /// Undo a container restore exactly: re-link what was linked,
    /// remove what was copied in, restore backed-up older files,
    /// leave kept local files alone. External copy must still exist
    /// (cleanup is deferred until the whole operation commits).
    @discardableResult
    static func rollbackContainerRestore(kind: String, src: String, dest: String) -> Bool {
        let fm = FileManager.default
        containerRestoreLock.lock()
        loadContainerRestoreJournalsLocked()
        let journal = containerRestoreJournals[src]
        let backupRoot = containerRestoreBackupRoots[src] ?? ""
        containerRestoreLock.unlock()
        guard let journal, !journal.isEmpty else {
            // No journal (or an empty one from a restore killed
            // before it recorded anything). The restore may still
            // have merged or the local tree may be pristine — we
            // cannot know. Re-running containerLinkChildren here
            // would move local-only children OUT and delete their
            // backups: the migration direction, i.e. the opposite
            // of undo, and unrecoverable for data that exists only
            // locally. Do nothing instead: the local tree stays
            // exactly as it was found, and health checks / the next
            // repair pass reconcile links from records and markers.
            clearContainerRestoreJournal(src)
            return true
        }
        var failed: [String] = []
        for e in journal.reversed() {
            switch e.action {
            case "link":
                // Restore the original link target exactly (stored
                // in the journal), not merely the external path.
                let target = e.linkTarget.isEmpty ? e.ext : e.linkTarget
                if !removeItem(e.local)
                    || (try? fm.createSymbolicLink(atPath: e.local,
                            withDestinationPath: target)) == nil {
                    failed.append(e.local)
                }
            case "copied", "createdLink":
                if !removeItem(e.local) { failed.append(e.local) }
            case "replaced":
                if !removeItem(e.local)
                    || !dittoCopy(from: e.backup, to: e.local).0 {
                    failed.append("\(e.local)（旧份备份在 \(e.backup)）")
                }
            case "createdDir":
                if let items = try? fm.contentsOfDirectory(atPath: e.local),
                   items.isEmpty { _ = removeItem(e.local) }
            default:
                break  // kept: local file was there before, untouched
            }
        }
        if failed.isEmpty {
            clearContainerRestoreJournal(src)
            return true
        }
        // Rollback incomplete: journal and backups are the only
        // record of the pre-restore state, so they must survive
        // for a retry / manual recovery. Never clear them here.
        lastContainerRestoreError = "回滚未完成，未能还原: "
            + failed.joined(separator: "；")
            + (backupRoot.isEmpty ? "" : "。回滚记录与备份保留在 \(backupRoot)，未清除")
        return false
    }
    @discardableResult
    static func containerRestoreChildren(kind: String, src: String, dest: String) -> Bool {
        lastContainerRestoreError = ""
        let fm = FileManager.default
        let backupRoot = NSHomeDirectory()
            + "/Library/Application Support/Papack/tx-journal-"
            + UUID().uuidString
        let journalFile = containerRestoreJournalFile(backupRoot: backupRoot)
        // A journal still on file for this src is from an earlier
        // restore that never committed/rolled back (killed
        // process): this restore supersedes it, so its backups
        // and journal file go now instead of leaking.
        clearContainerRestoreJournal(src)
        _ = writeContainerRestoreJournalHeader(
            file: journalFile,
            header: ContainerRestoreJournalHeader(
                src: src, kind: kind, dest: dest, backupRoot: backupRoot))
        var journal: [ContainerRestoreEntry] = []
        func record(_ entry: ContainerRestoreEntry) {
            journal.append(entry)
            if !appendContainerRestoreJournalEntry(
                file: journalFile, entry: entry),
               lastContainerRestoreError.isEmpty {
                lastContainerRestoreError =
                    "回滚记录落盘失败（内存记录仍在，进程被杀后可能无法回滚）"
            }
        }
        func fail(_ path: String, _ why: String) -> Bool {
            lastContainerRestoreError = "\((path as NSString).lastPathComponent) \(why)"
            return false
        }
        func merge(ext: String, local: String) -> Bool {
            let name = (ext as NSString).lastPathComponent
            if name == ".DS_Store"
                || name == ".com.apple.containermanagerd.metadata.plist" {
                return true
            }
            if let t = linkTarget(ext) {
                if linkTarget(local) == t { return true }
                if exists(local) || isSymlink(local) { return true }
                guard (try? fm.createSymbolicLink(
                    atPath: local, withDestinationPath: t)) != nil
                else { return fail(local, "骨架链接重建失败") }
                record(ContainerRestoreEntry(
                    local: local, ext: ext, action: "createdLink", backup: ""))
                return true
            }
            if isSymlink(local) {
                // Remember the original destination exactly: both
                // the failure restore below and a later rollback
                // must recreate this link, not a guessed ext path.
                let origTarget = linkTarget(local) ?? ext
                _ = try? fm.removeItem(atPath: local)
                if exists(local) || isSymlink(local) {
                    return fail(local, "子项链接删除失败")
                }
                guard dittoCopy(from: ext, to: local).0
                else {
                    // Put the link back: failure leaves pre-state.
                    _ = try? fm.createSymbolicLink(
                        atPath: local, withDestinationPath: origTarget)
                    return fail(local, "子项拷回失败")
                }
                record(ContainerRestoreEntry(
                    local: local, ext: ext, action: "link", backup: "",
                    linkTarget: origTarget))
                return true
            }
            if !exists(local) {
                guard dittoCopy(from: ext, to: local).0
                else { return fail(local, "子项拷回失败") }
                record(ContainerRestoreEntry(
                    local: local, ext: ext, action: "copied", backup: ""))
                return true
            }
            var eDir: ObjCBool = false, lDir: ObjCBool = false
            _ = fm.fileExists(atPath: ext, isDirectory: &eDir)
            _ = fm.fileExists(atPath: local, isDirectory: &lDir)
            if eDir.boolValue && lDir.boolValue {
                var ok = true
                for e in (try? fm.contentsOfDirectory(atPath: ext)) ?? [] {
                    if !merge(ext: ext + "/" + e, local: local + "/" + e) {
                        ok = false
                    }
                }
                return ok
            }
            if !eDir.boolValue && !lDir.boolValue {
                let ea = try? fm.attributesOfItem(atPath: ext)
                let la = try? fm.attributesOfItem(atPath: local)
                let eSize = (ea?[.size] as? NSNumber)?.int64Value ?? -1
                let lSize = (la?[.size] as? NSNumber)?.int64Value ?? -2
                let eDate = ea?[.modificationDate] as? Date ?? .distantPast
                let lDate = la?[.modificationDate] as? Date ?? .distantPast
                // Kept only when local is newer/equal, or when the
                // external copy is newer by under 2s AND same size
                // AND hash-identical (mtime granularity makes that
                // window ambiguous). Same size + near mtime alone
                // is not identity: different content in that window
                // must not silently keep the older local file, and
                // a clearly newer external copy wins without hashing.
                var identicalInWindow = false
                if eSize == lSize, eSize >= 0, eDate > lDate,
                   eDate.timeIntervalSince(lDate) < 2,
                   let lh = sha256(ofFile: local),
                   let eh = sha256(ofFile: ext) {
                    identicalInWindow = lh == eh
                }
                if lDate >= eDate || identicalInWindow {
                    record(ContainerRestoreEntry(
                        local: local, ext: ext, action: "kept", backup: ""))
                    return true
                }
            }
            // External newer, or type mismatch: back the older local
            // side up first (rollback must restore it exactly), then
            // trash it and copy external in.
            let rel = ext.hasPrefix(dest + "/")
                ? String(ext.dropFirst(dest.count + 1)) : name
            let backup = backupRoot + "/" + rel
            try? fm.createDirectory(
                atPath: (backup as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            guard dittoCopy(from: local, to: backup).0
            else { return fail(local, "旧份备份失败，未动") }
            let (trashed, msg) = trashItem(local)
            guard trashed else {
                _ = removeItem(backup)
                return fail(local, "旧份移入废纸篓失败: \(msg)")
            }
            guard dittoCopy(from: ext, to: local).0 else {
                _ = dittoCopy(from: backup, to: local)
                return fail(local, "子项拷回失败")
            }
            record(ContainerRestoreEntry(
                local: local, ext: ext, action: "replaced", backup: backup))
            return true
        }
        var rels = containerRelDirs(kind: kind, root: dest)
        if kind != "GroupContainers" {
            for extra in ["Data/Library/Preferences",
                          "Data/Library/Saved Application State"]
            where exists(dest + "/" + extra) && !rels.contains(extra) {
                rels.append(extra)
            }
        }
        var ok = true
        // Legacy metadata symlink (linked out by older builds):
        // merge() skips metadata, so without this the link would
        // survive restore and dangle once the external copy is
        // cleaned, then scans resurrect a stale record from it.
        // Remove the link only; containermanagerd rebuilds the
        // real metadata file. Journaled as "link" so a rollback
        // recreates the exact original link.
        let metaLocal = src + "/.com.apple.containermanagerd.metadata.plist"
        if let origTarget = linkTarget(metaLocal) {
            if removeItem(metaLocal) {
                record(ContainerRestoreEntry(
                    local: metaLocal,
                    ext: dest + "/.com.apple.containermanagerd.metadata.plist",
                    action: "link", backup: "", linkTarget: origTarget))
            } else {
                _ = fail(metaLocal, "元数据链接删除失败")
                ok = false
            }
        }
        for rel in rels {
            let sdir = rel.isEmpty ? src : src + "/" + rel
            let ddir = rel.isEmpty ? dest : dest + "/" + rel
            if !exists(sdir) {
                try? fm.createDirectory(atPath: sdir, withIntermediateDirectories: true)
                record(ContainerRestoreEntry(
                    local: sdir, ext: ddir, action: "createdDir", backup: ""))
            }
            for e in (try? fm.contentsOfDirectory(atPath: ddir)) ?? [] {
                if !merge(ext: ddir + "/" + e, local: sdir + "/" + e) {
                    ok = false
                }
            }
        }
        storeContainerRestoreJournal(
            src: src, journal: journal,
            backupRoot: backupRoot, journalFile: journalFile)
        if !ok {
            // Single-item atomicity: undo every child already merged.
            _ = rollbackContainerRestore(kind: kind, src: src, dest: dest)
        }
        return ok
    }
    /// Build the local skeleton from the external copy (source missing
    /// or legacy whole-container symlink) and link the children.
    /// Skeleton copy skips migrated children contents (no big copy).
    @discardableResult
    static func containerMakeSkeleton(kind: String, src: String, dest: String) -> Bool {
        let fm = FileManager.default
        if isSymlink(src) { _ = removeItem(src) }
        if exists(src) { return containerLinkChildren(kind: kind, src: src, dest: dest) }
        let relDirs = Set(containerRelDirs(kind: kind, root: dest))
        func copyRec(_ s: String, _ d: String, _ rel: String) -> Bool {
            try? fm.createDirectory(atPath: d, withIntermediateDirectories: true)
            for e in (try? fm.contentsOfDirectory(atPath: s)) ?? [] {
                let sp = s + "/" + e, dp = d + "/" + e
                let r = rel.isEmpty ? e : rel + "/" + e
                // Never recreate a metadata symlink in the local
                // skeleton (see containerLinkChildren).
                if e == ".com.apple.containermanagerd.metadata.plist",
                   isSymlink(sp) { continue }
                if let t = linkTarget(sp) {
                    _ = try? fm.createSymbolicLink(atPath: dp, withDestinationPath: t)
                    continue
                }
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: sp, isDirectory: &isDir), isDir.boolValue {
                    if relDirs.contains(r) {
                        try? fm.createDirectory(atPath: dp, withIntermediateDirectories: true)
                    } else if !copyRec(sp, dp, r) { return false }
                } else if (try? fm.copyItem(atPath: sp, toPath: dp)) == nil {
                    return false
                }
            }
            return true
        }
        guard copyRec(dest, src, "") else { return false }
        return containerLinkChildren(kind: kind, src: src, dest: dest)
    }

    static func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }
    static func bundleID(ofApp path: String) -> String {
        // Read Info.plist directly: Bundle(url:) caches per path in a
        // long-running process and returns stale info after an app at
        // the same path was deleted/replaced (migrate/restore cycle).
        infoPlist(ofApp: path)?["CFBundleIdentifier"] as? String ?? ""
    }
    static func infoPlist(ofApp path: String) -> [String: Any]? {
        let plist = path + "/Contents/Info.plist"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: plist)) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
    /// (short version, build) e.g. ("1.2.3", "456")
    static func appVersion(ofApp path: String) -> (String, String) {
        let info = infoPlist(ofApp: path)
        return (info?["CFBundleShortVersionString"] as? String ?? "",
                info?["CFBundleVersion"] as? String ?? "")
    }
    /// Numeric dotted compare: -1 a<b, 0 equal, 1 a>b. Non-numeric parts
    /// compare lexically. Empty version sorts lowest.
    static func compareVersions(_ a: String, _ b: String) -> Int {
        if a == b { return 0 }
        if a.isEmpty { return -1 }
        if b.isEmpty { return 1 }
        let pa = a.split(separator: ".").map(String.init)
        let pb = b.split(separator: ".").map(String.init)
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : "0"
            let y = i < pb.count ? pb[i] : "0"
            if let xi = Int(x), let yi = Int(y) {
                if xi != yi { return xi < yi ? -1 : 1 }
            } else if x != y {
                return x < y ? -1 : 1
            }
        }
        return 0
    }
    /// Newer = short version higher, or equal short + higher build.
    static func isNewerVersion(_ a: (String, String), than b: (String, String)) -> Bool {
        let c = compareVersions(a.0, b.0)
        if c != 0 { return c > 0 }
        return compareVersions(a.1, b.1) > 0
    }
    /// For /Volumes/<name>/... paths: is that volume actually mounted?
    /// Prevents creating a fake folder on the internal disk when the
    /// external disk is unplugged or renamed.
    static func volumeMounted(forPath path: String) -> Bool {
        guard path.hasPrefix("/Volumes/") else { return true }
        let parts = path.split(separator: "/")
        guard parts.count >= 2 else { return true }
        let vol = "/Volumes/\(parts[1])"
        guard exists(vol) else { return false }
        let resolved = (vol as NSString).resolvingSymlinksInPath
        if resolved == "/" { return true }  // startup disk alias
        func device(_ p: String) -> NSNumber? {
            (try? FileManager.default.attributesOfItem(atPath: p))?[.systemNumber] as? NSNumber
        }
        guard let dv = device(vol), let dr = device("/") else { return true }
        return dv != dr
    }
    static func isAppStoreApp(_ path: String) -> Bool {
        exists(path + "/Contents/_MASReceipt/receipt")
    }
    /// Migration risk grading. Some apps break or misbehave when the
    /// bundle lives on an external disk behind a symlink: Adobe CC
    /// (hardcoded paths/updater), VMs, VPN/system-extension apps
    /// (extension registered by path), Docker. Ordinary apps: no badge.
    /// Returns (level, reason): 0 normal, 1 caution, 2 not recommended.
    static func migrationRisk(name: String, bundleID: String, path: String) -> (Int, String) {
        let bid = bundleID.lowercased()
        let nm = name.lowercased()
        if bid.hasPrefix("com.adobe.") || nm.contains("adobe") || nm.contains("photoshop")
            || nm.contains("illustrator") || nm.contains("premiere") || nm.contains("after effects") {
            return (2, "Adobe 应用路径写死、更新器易出问题")
        }
        if bid.hasPrefix("com.parallels.") || bid.hasPrefix("com.vmware.")
            || bid.hasPrefix("org.virtualbox.") || bid.hasPrefix("com.docker.")
            || nm.contains("parallels") || nm.contains("vmware") || nm.contains("virtualbox") {
            return (2, "虚拟机/Docker 类应用对磁盘位置敏感")
        }
        let fm = FileManager.default
        let sysExt = path + "/Contents/Library/SystemExtensions"
        if let items = try? fm.contentsOfDirectory(atPath: sysExt), !items.isEmpty {
            return (2, "带系统扩展（VPN/网络类），扩展按路径注册")
        }
        let vpnIDs = ["io.tailscale", "com.tailscale", "app.hiddify", "com.clash",
                      "com.surge", "com.liguangming.shadowsocksx", "org.torproject"]
        if vpnIDs.contains(where: { bid.hasPrefix($0) }) || nm.contains("tailscale")
            || nm.contains("hiddify") || nm.contains("clash") || nm.contains("surge") {
            return (2, "VPN/代理类应用，网络扩展按路径注册")
        }
        if bid == "com.apple.dt.xcode" {
            return (1, "Xcode 用官方「大型 App 装外置盘」更稳，插件/模拟器路径多")
        }
        if bid.hasPrefix("com.microsoft.") {
            return (1, "微软应用不在 /Applications 可能反复弹钥匙串/登录")
        }
        for sub in ["/Contents/Library/PrivilegedHelperTools", "/Contents/Library/LaunchDaemons"] {
            if let items = try? fm.contentsOfDirectory(atPath: path + sub), !items.isEmpty {
                return (1, "带特权助手/后台服务，更新时可能要重装")
            }
        }
        return (0, "")
    }
    /// Predict how this app updates once it lives on the external
    /// disk, so the migrate dialog can say what will happen before
    /// it happens (web research 2026-12-20): Sparkle/Electron update
    /// in place on the external copy; App Store and Homebrew tend to
    /// install the new version back on the internal disk (duplicate,
    /// handled in 待处理 by merging back out); Microsoft/Adobe
    /// expect /Applications. Unknown updaters fall back to the same
    /// duplicate handling, so every route is covered either way.
    static func updateRoutePrediction(name: String, bundleID: String,
                                      path: String) -> String {
        let bid = bundleID.lowercased()
        if isAppStoreApp(path) {
            return "更新预判：App Store 更新可能装回本机变双份；打开 Papack 会在「待处理」自动合并迁回外置盘（数据同名选较新，本地不留）。"
        }
        if bid.hasPrefix("com.adobe.") || bid.hasPrefix("com.microsoft.") {
            return "更新预判：微软/Adobe 期望装在本机，更新器可能装回本机或报错；变双份时「待处理」自动合并迁回外置盘。"
        }
        let fm = FileManager.default
        let frameworks = path + "/Contents/Frameworks"
        let fw = (try? fm.contentsOfDirectory(atPath: frameworks)) ?? []
        if fw.contains(where: { $0.lowercased().hasPrefix("sparkle") })
            || infoPlist(ofApp: path)?["SUFeedURL"] != nil {
            return "更新预判：Sparkle 原地更新外置本体，一般不变双份。"
        }
        if fw.contains(where: { $0.lowercased().hasPrefix("electron") }) {
            return "更新预判：Electron 多为原地更新外置本体，一般不变双份；个别更新器装回本机变双份时「待处理」自动合并迁回。"
        }
        func norm(_ x: String) -> String {
            x.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let wanted = Set([norm(name),
                          norm((bundleID as NSString).pathExtension)])
        for caskroom in ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"] {
            let tokens = (try? fm.contentsOfDirectory(atPath: caskroom)) ?? []
            if tokens.contains(where: { wanted.contains(norm($0)) }) {
                return "更新预判：Homebrew 更新可能装回本机变双份；打开 Papack 会在「待处理」自动合并迁回外置盘（数据同名选较新，本地不留）。"
            }
        }
        return "更新预判：更新方式未知；若装回本机变双份，「待处理」自动合并迁回外置盘（数据同名选较新，本地不留）。"
    }
    /// After an app moves (migrate/restore/update), refresh system
    /// registration so Dock/Launchpad/Spotlight point at the new
    /// location instead of showing a question mark.
    /// Papack 启动台启动器标记：~/Applications 里的真实小 .app，
    /// Info.plist 带 PapackLauncherTarget 指向外置本体。
    /// macOS 26/27 的 Apps（原启动台）是 Spotlight 应用库，只收录
    /// /Applications、~/Applications 里的真实应用包；符号链接被
    /// LaunchServices 解析到外置路径（directory=Other），Finder
    /// 别名是 alias-file 不是应用包，两者都只进搜索、不进浏览列表。
    static func launcherTarget(ofApp path: String) -> String? {
        // Direct plist read, NOT Bundle(url:): the GUI process cached
        // the deleted stub's bundle info, so after restore+migrate the
        // stub looked healthy while missing on disk and repair
        // reported "一切正常" with no Launchpad icon (2026-12-19).
        guard exists(path),
              let t = infoPlist(ofApp: path)?["PapackLauncherTarget"] as? String,
              !t.isEmpty else { return nil }
        return t
    }
    /// Dock tile bookmark health. The tile's file-data path string can
    /// look right while its bookmark points at a deleted inode (app
    /// restored then migrated again at the same path): Dock shows a
    /// question mark. Path-string checks alone misreport this as OK.
    static func dockBookmarkOK(_ tile: [String: Any], expected: [String]) -> Bool {
        guard let book = tile["book"] as? Data else { return false }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: book,
                                 options: [.withoutUI], relativeTo: nil,
                                 bookmarkDataIsStale: &stale),
              !stale, exists(url.path) else { return false }
        let resolved = (url.path as NSString).resolvingSymlinksInPath
        return expected.contains {
            $0 == url.path || ($0 as NSString).resolvingSymlinksInPath == resolved
        }
    }
    static func dockBookmark(forPath path: String) -> Data? {
        try? URL(fileURLWithPath: path).bookmarkData(
            options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }
    static func refreshAppRegistration(_ paths: [String]) {
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        for path in paths where exists(path) {
            _ = run(lsregister, ["-f", path])
            _ = run("/usr/bin/mdimport", [path])
        }
        DispatchQueue.main.async {
            for path in paths { NSWorkspace.shared.noteFileSystemChanged(path) }
        }
    }

    static let lsregisterPath = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    static func isTrashPath(_ path: String) -> Bool {
        path.contains("/.Trash/") || path.contains("/.Trashes/")
    }
    /// Nested .app bundles inside an app (Electron helpers, updaters,
    /// file browsers): each gets its own LaunchServices registration
    /// and shows up as a blank/broken icon in Spotlight/Launchpad
    /// after the parent app is deleted (WorkBuddy AI 2026-12-20).
    static func nestedAppPaths(_ root: String) -> [String] {
        guard exists(root) else { return [] }
        var out: [String] = []
        if let en = FileManager.default.enumerator(atPath: root) {
            for case let rel as String in en where rel.hasSuffix(".app") {
                out.append(root + "/" + rel)
            }
        }
        return out
    }
    /// Unregister app bundles (and nested helpers) from
    /// LaunchServices so deleted/trashed apps stop showing broken
    /// icons in Launchpad/Spotlight. Files themselves are untouched:
    /// a trashed app stays recoverable, Put Back re-registers it.
    @discardableResult
    static func unregisterAppRegistration(_ paths: [String]) -> Int {
        var all = Set<String>()
        for p in paths where !p.isEmpty {
            all.insert(p)
            for n in nestedAppPaths(p) { all.insert(n) }
        }
        for p in all.sorted() { _ = run(lsregisterPath, ["-u", p]) }
        // No noteFileSystemChanged here: it makes LaunchServices
        // rescan the trashed bundle and re-register it, resurrecting
        // the broken icon this just removed (verified 2026-12-20).
        return all.count
    }
    static func dockBookmarkResolvedPath(_ tile: [String: Any]) -> String? {
        guard let book = tile["book"] as? Data else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: book,
                                 options: [.withoutUI], relativeTo: nil,
                                 bookmarkDataIsStale: &stale)
        else { return nil }
        return url.path
    }
    /// Copies of an app bundle sitting in Trash (home + every mounted
    /// volume's .Trashes), including Finder's conflict-renamed
    /// "Name HH.MM.SS.app" when the bundle ID matches.
    static func trashAppCopies(baseName: String, bundleID: String) -> [String] {
        let fm = FileManager.default
        var dirs = [NSHomeDirectory() + "/.Trash"]
        for vol in (try? fm.contentsOfDirectory(atPath: "/Volumes")) ?? [] {
            let trashes = "/Volumes/\(vol)/.Trashes"
            for uid in (try? fm.contentsOfDirectory(atPath: trashes)) ?? [] {
                dirs.append(trashes + "/" + uid)
            }
        }
        let stem = baseName.hasSuffix(".app")
            ? String(baseName.dropLast(4)) : baseName
        var out: [String] = []
        for dir in dirs {
            for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? []
            where e.hasSuffix(".app") {
                let p = dir + "/" + e
                if e == baseName { out.append(p); continue }
                if e.hasPrefix(stem + " "), !bundleID.isEmpty,
                   Self.bundleID(ofApp: p).lowercased() == bundleID.lowercased() {
                    out.append(p)
                }
            }
        }
        return out
    }
    /// LaunchServices registrations that render as broken/blank
    /// icons: bundles in Trash, install/restore temp bundles, and
    /// paths that no longer exist on a mounted volume (deleted app
    /// + its nested helpers). Apps on an unmounted volume are never
    /// listed: not plugged in is not deleted.
    static func staleRegisteredAppPaths() -> [String] {
        let (_, dump) = run(lsregisterPath, ["-dump"])
        var out = Set<String>()
        for raw in dump.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("path:") else { continue }
            var p = String(line.dropFirst(5))
                .trimmingCharacters(in: .whitespaces)
            if let r = p.range(of: " (0x", options: .backwards) {
                p = String(p[..<r.lowerBound])
            }
            guard p.contains(".app") else { continue }
            if isTrashPath(p) { out.insert(p); continue }
            if p.contains(".app.restoring") || p.contains(".app.installing") {
                // Skip an install/restore still in flight.
                if exists(p),
                   let m = (try? FileManager.default
                       .attributesOfItem(atPath: p))?[.modificationDate] as? Date,
                   Date().timeIntervalSince(m) < 600 { continue }
                out.insert(p)
                continue
            }
            if !exists(p) && !isSymlink(p) && volumeMounted(forPath: p) {
                out.insert(p)
            }
        }
        return out.sorted()
    }

    /// The system re-registers a just-trashed bundle a few seconds
    /// after the move (verified 2026-12-20: registration returns
    /// 2-4s after delete, manual unregister afterwards sticks).
    /// Repeat the unregister on a delay so the broken icon does
    /// not resurrect; the GUI process lives long enough for this.
    static func unregisterAppRegistrationDelayed(_ paths: [String]) {
        let snapshot = paths
        for delay in [6.0, 20.0, 45.0] {
            DispatchQueue.global(qos: .utility)
                .asyncAfter(deadline: .now() + delay) {
                    // Recompute the stale list at fire time: moving
                    // a bundle to Trash makes the system rescan the
                    // whole Trash and re-register every trashed app,
                    // not just the one just deleted (2026-12-20).
                    unregisterAppRegistration(
                        snapshot + staleRegisteredAppPaths())
                }
        }
    }
    /// Orphaned install/restore temp bundles sitting in an
    /// Applications folder (.Name.app.installing.<ver> from the
    /// App Store, Name.app.restoring from Papack). The system
    /// rescans Applications and re-registers their nested helpers
    /// within seconds, so unregistering alone never sticks: the
    /// temp bundle itself must leave (to Trash, recoverable).
    /// In-flight installs are protected by age: restoring temp
    /// older than 10 min, installing temp older than 10 min when
    /// the finished app is already in place, else older than a day.
    static func staleTempAppBundles() -> [String] {
        let fm = FileManager.default
        var out: [String] = []
        for dir in ["/Applications", NSHomeDirectory() + "/Applications"] {
            for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                let isRestoring = e.hasSuffix(".app.restoring")
                let isInstalling = e.contains(".app.installing")
                guard isRestoring || isInstalling else { continue }
                let p = dir + "/" + e
                guard let m = (try? fm.attributesOfItem(atPath: p))?[
                    .modificationDate] as? Date else { continue }
                let age = Date().timeIntervalSince(m)
                if isRestoring {
                    if age > 600 { out.append(p) }
                    continue
                }
                var finalBase = e
                if finalBase.hasPrefix(".") {
                    finalBase = String(finalBase.dropFirst())
                }
                if let r = finalBase.range(of: ".app.installing") {
                    finalBase = String(finalBase[..<r.lowerBound]) + ".app"
                }
                let finished = exists(dir + "/" + finalBase)
                if (finished && age > 600) || age > 86400 {
                    out.append(p)
                }
            }
        }
        return out.sorted()
    }
    static func allocatedSize(_ path: String) -> Int64 {
        allocatedSize(path, deadline: nil)
    }
    /// deadline 非空时超时返回 -2（超时跳过），不返回半成品大小。
    private static func allocatedSize(_ path: String, deadline: Date?) -> Int64 {
        let url = URL(fileURLWithPath: path)
        // Single-file entries (HTTPStorages/<id>.binarycookies):
        // enumerator yields nothing for a plain file.
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir),
           !isDir.boolValue {
            let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey,
                .fileAllocatedSizeKey, .fileSizeKey]
            if let v = try? url.resourceValues(forKeys: keys) {
                return Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize
                             ?? v.fileSize ?? 0)
            }
            return ((try? FileManager.default.attributesOfItem(
                atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        var total: Int64 = 0
        var seen = 0
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        if let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) {
            for case let f as URL in en {
                seen += 1
                if let deadline, seen % 256 == 0, Date() > deadline { return -2 }
                if let v = try? f.resourceValues(forKeys: Set(keys)), v.isRegularFile == true {
                    total += Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
                }
            }
        }
        return total
    }
    /// 带超时的大小计算，给列表刷新用：单条卡住（掉线的 NAS/SMB、
    /// 超大容器）超时跳过返回 -2，绝不拖住整个「正在计算大小」。
    /// 后台线程靠 deadline 自行停下；单个 stat 真卡死时放弃等待，
    /// 界面照常往下走。迁移/验证路径仍用无超时版，不受影响。
    static func allocatedSize(_ path: String, timeout: TimeInterval) -> Int64 {
        final class Box: @unchecked Sendable {
            var value: Int64 = -2
            let lock = NSLock()
        }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        let deadline = Date().addingTimeInterval(timeout)
        DispatchQueue.global(qos: .utility).async {
            let v = allocatedSize(path, deadline: deadline)
            box.lock.lock(); box.value = v; box.lock.unlock()
            sem.signal()
        }
        if sem.wait(timeout: .now() + timeout + 1) == .timedOut { return -2 }
        box.lock.lock(); defer { box.lock.unlock() }
        return box.value
    }
    /// True if the folder holds real data files. Ignores our marker,
    /// .DS_Store and the container-manager metadata plist, and empty
    /// directory skeletons macOS recreates when an app launches with its
    /// data link topped by a real folder. Used to tell "empty folder
    /// topped the link" / "external copy is empty" from true doubles:
    /// only a side with NO real data may ever be replaced automatically.
    static func hasRealData(_ path: String) -> Bool {
        realFileCount(path) > 0
    }
    static func realFileCount(_ path: String) -> Int {
        let ignored: Set<String> = [".DS_Store", ".papack.json",
            ".com.apple.containermanagerd.metadata.plist"]
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        else { return 0 }
        if !isDir.boolValue {
            return ignored.contains((path as NSString).lastPathComponent) ? 0 : 1
        }
        var count = 0
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        if let en = FileManager.default.enumerator(at: URL(fileURLWithPath: path),
                                                   includingPropertiesForKeys: keys) {
            for case let f as URL in en {
                if ignored.contains(f.lastPathComponent) { continue }
                if let v = try? f.resourceValues(forKeys: Set(keys)),
                   v.isRegularFile == true || v.isSymbolicLink == true {
                    count += 1
                }
            }
        }
        return count
    }
    /// Newest modification date inside a folder (for double-data
    /// reports, so the user can see which side looks current). A
    /// plain file returns its own mtime: enumerating a file yields
    /// nothing, and nil here read as distantPast in merge conflict
    /// resolution, so a newer local file always lost to a folder.
    static func newestMtime(_ path: String) -> Date? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        else { return nil }
        if !isDir.boolValue {
            return (try? FileManager.default.attributesOfItem(atPath: path))?[
                .modificationDate] as? Date
        }
        var newest: Date? = nil
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        if let en = FileManager.default.enumerator(at: URL(fileURLWithPath: path),
                                                   includingPropertiesForKeys: keys) {
            for case let f as URL in en {
                guard let v = try? f.resourceValues(forKeys: Set(keys)),
                      v.isRegularFile == true,
                      let d = v.contentModificationDate else { continue }
                if newest == nil || d > newest! { newest = d }
            }
        }
        return newest
    }
    @discardableResult
    static func run(_ exe: String, _ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
    /// True when `path` (or its nearest existing ancestor) is on a
    /// network volume (SMB/NFS/AFP/WebDAV), e.g. the NAS share.
    static func isNetworkPath(_ path: String) -> Bool {
        var cur = path
        while !cur.isEmpty && cur != "/" && !exists(cur) {
            cur = (cur as NSString).deletingLastPathComponent
        }
        var st = statfs()
        guard statfs(cur, &st) == 0 else { return false }
        let type = withUnsafeBytes(of: &st.f_fstypename) { raw in
            String(cString: raw.baseAddress!.assumingMemoryBound(to: CChar.self))
        }
        return ["smbfs", "nfs", "afpfs", "webdav"].contains(type)
    }
    /// Connection label shown beside the green dot in the sidebar:
    /// network volumes by protocol, local external volumes as USB.
    static func connectionLabel(forPath path: String) -> String {
        var cur = path
        while !cur.isEmpty && cur != "/" && !exists(cur) {
            cur = (cur as NSString).deletingLastPathComponent
        }
        var st = statfs()
        guard statfs(cur, &st) == 0 else { return "" }
        let type = withUnsafeBytes(of: &st.f_fstypename) { raw in
            String(cString: raw.baseAddress!.assumingMemoryBound(to: CChar.self))
        }
        switch type {
        case "smbfs": return "SMB"
        case "nfs": return "NFS"
        case "afpfs": return "AFP"
        case "webdav": return "WebDAV"
        default: return cur.hasPrefix("/Volumes/") ? "USB" : ""
        }
    }
    /// x86_64-only app (runs through Rosetta, no arm64 slice).
    /// Verified 2026-12-20: Transmit 5.11.7 (x86_64-only) crashes
    /// at launch from NAS SMB (NSNib load exception in
    /// PCDualPaneSplitViewController), same copy on USB APFS and
    /// on the internal disk opens fine. Rosetta + SMB resource
    /// loading is unreliable, so treat like Electron below.
    static func isRosettaOnlyApp(_ path: String) -> Bool {
        guard let info = infoPlist(ofApp: path),
              let exe = info["CFBundleExecutable"] as? String, !exe.isEmpty
        else { return false }
        let (code, out) = run("/usr/bin/file",
                              [path + "/Contents/MacOS/" + exe])
        return code == 0 && out.contains("x86_64") && !out.contains("arm64")
    }
    private static var networkBlockCache: [String: String?] = [:]
    private static let networkBlockCacheLock = NSLock()
    /// Why this app's bundle must not go on a network volume
    /// (NAS/SMB/NFS/AFP/WebDAV), or nil when it may. Data folders
    /// on the NAS are fine; the bundle is the problem. Full audit
    /// 2026-12-20, verified by copying real apps to the NAS share
    /// and launching them there:
    /// - Electron/Chromium/CEF/NW.js (incl. Chrome/Edge/Quark/QQ/
    ///   WeChat mini-program runtimes, found via icudtl.dat outside
    ///   Flutter): icudtl.dat not found, SIGTRAP (ZCode verified).
    /// - Intel/Rosetta-only: NSNib/resource load crash (Transmit).
    /// - Hardened-runtime signed apps WITHOUT the
    ///   disable-library-validation entitlement: kernel kills them
    ///   at launch on SMB with SIGKILL (Code Signature Invalid /
    ///   Invalid Page) even though codesign --verify passes and
    ///   the copy is byte-identical (Keka, MediaInfo, PlayCover,
    ///   FinderRight, Blackmagic Disk Speed Test, Spark verified;
    ///   twice each for Keka/MediaInfo). Exceptions verified to
    ///   launch from NAS: no-runtime/adhoc signatures (SenPlayer,
    ///   qbittorrent, Finallyshell, SWizardNeo), runtime +
    ///   disable-library-validation (IINA), runtime +
    ///   hardened-process entitlements (CotEditor). This alone
    ///   covers most modern Developer ID apps: NAS is for data,
    ///   the bundle belongs on the internal disk or USB APFS.
    /// - System/network/driver extensions: Apple requires the
    ///   containing app in an Applications directory to activate.
    /// - LaunchDaemons/agents, login items, privileged helpers,
    ///   XPC services: launchd starts them at boot/login, when the
    ///   NAS may not be mounted, and TCC network-volume rules bite.
    /// - App extensions (.appex: FinderSync, QuickLook, widgets,
    ///   FileProvider, Safari, share...), Spotlight importers,
    ///   preference panes, screen savers, audio plug-ins, input
    ///   methods, kernel extensions: registration/discovery via
    ///   LaunchServices/PlugInKit from a network volume is
    ///   unreliable (pluginkit kept pointing at the internal copy
    ///   in testing), so the feature silently dies.
    /// - Known vendor/category apps whose updater, licensing,
    ///   hypervisor, anti-cheat or sync engine assumes a local
    ///   disk: Adobe, Microsoft, VM/container, VPN/security/
    ///   backup, Xcode and big IDEs, browsers, game launchers,
    ///   meeting apps with virtual camera/helper, password
    ///   managers (native messaging), cloud-sync/FileProvider,
    ///   Wine/CrossOver, DAW/license-dongle apps.
    /// - Bundle contents SMB cannot faithfully store: setuid/
    ///   setgid files, hard links, case-colliding names, SMB-
    ///   illegal names (:*?"<>|\, trailing dot/space, DOS device
    ///   names), resource-fork xattrs, absolute symlinks back
    ///   into the bundle, paths that would exceed PATH_MAX.
    /// - iOS/Catalyst wrappers, anti-cheat/license markers
    ///   (EasyAntiCheat, BattlEye, Denuvo, PACE/iLok, CodeMeter).
    /// - Unsigned bundles (arm64 code must at least be ad-hoc
    ///   signed; on SMB signature validation is stricter still).
    static func networkBundleBlockMessage(_ path: String, _ name: String,
                                          destFolder: String = "") -> String? {
        let resolved = exists(path)
            ? (path as NSString).resolvingSymlinksInPath : path
        let exeRel = (infoPlist(ofApp: resolved)?["CFBundleExecutable"]
                      as? String) ?? ""
        let exeAttrs = try? FileManager.default.attributesOfItem(
            atPath: resolved + "/Contents/MacOS/" + exeRel)
        // Key must change when bundle structure changes even if the
        // executable is untouched (an update adding an .appex or a
        // LaunchDaemon): Info.plist, Contents/PlugIns and
        // Contents/Library directory mtimes cover those additions.
        func mtime(_ p: String) -> Double {
            ((try? FileManager.default.attributesOfItem(atPath: p))?[
                .modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        }
        let cacheKey = resolved + "|" + destFolder + "|"
            + "\((exeAttrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
            + "|\((exeAttrs?[.size] as? NSNumber)?.int64Value ?? 0)"
            + "|\(mtime(resolved + "/Contents/Info.plist"))"
            + "|\(mtime(resolved + "/Contents/PlugIns"))"
            + "|\(mtime(resolved + "/Contents/Library"))"
        networkBlockCacheLock.lock()
        if let hit = networkBlockCache[cacheKey] {
            networkBlockCacheLock.unlock()
            return hit
        }
        networkBlockCacheLock.unlock()
        let reason = networkBundleBlockReason(resolved, name,
                                              destFolder: destFolder)
        let msg = reason.map {
            "\(name) \($0)，应用本体不能放 NAS/SMB 网络盘。"
            + "已拦截，整组未动，没有丢数据。数据可以单独迁到 NAS；"
            + "应用本体请留本机，或迁到 USB 外置盘（APFS）。"
        }
        networkBlockCacheLock.lock()
        networkBlockCache[cacheKey] = msg
        networkBlockCacheLock.unlock()
        return msg
    }
    private static func networkBundleBlockReason(_ path: String,
                                                 _ name: String,
                                                 destFolder: String) -> String? {
        let fm = FileManager.default
        let bid = bundleID(ofApp: path).lowercased()
        let nm = name.lowercased()
        func bidHas(_ prefixes: [String]) -> Bool {
            prefixes.contains { bid.hasPrefix($0) }
        }
        func nameHas(_ words: [String]) -> Bool {
            words.contains { nm.contains($0) }
        }
        // Known vendor/category apps (local-disk assumptions).
        if bidHas(["com.adobe."]) || nameHas(["adobe", "photoshop",
                "illustrator", "premiere", "after effects", "lightroom"]) {
            return "是 Adobe 应用（路径/更新器/授权写死本机位置，大小写敏感）"
        }
        if bidHas(["com.microsoft."]) {
            return "是微软应用（AutoUpdate/授权期望装在 /Applications）"
        }
        if bidHas(["com.parallels.", "com.vmware.", "org.virtualbox.",
                   "com.docker.", "dev.orbstack.", "io.podman",
                   "com.utmapp.", "com.utm."])
            || nameHas(["parallels", "vmware", "virtualbox", "docker",
                        "orbstack", "podman"]) {
            return "是虚拟机/容器类应用（hypervisor/特权助手/系统扩展按本机路径注册）"
        }
        if bidHas(["io.tailscale", "com.tailscale", "app.hiddify",
                   "com.clash", "com.surge", "com.liguangming.shadowsocksx",
                   "org.torproject", "org.wireguard", "com.nordvpn",
                   "com.expressvpn", "net.mullvad", "at.obdev.littlesnitch",
                   "com.objective-see", "com.bombich.ccc", "com.backblaze",
                   "com.arqbackup", "com.econtechnologies.chronosync",
                   "com.crowdstrike", "com.sentinelone", "org.openvpn",
                   "com.paloaltonetworks", "com.fortinet", "com.zscaler",
                   "com.cloudflare.warp", "com.cisco.anyconnect",
                   "com.shadowrocket", "com.stash", "com.loon"])
            || nameHas(["tailscale", "hiddify", "clash", "surge",
                        "wireguard", "little snitch", "backblaze"]) {
            return "是 VPN/安全/备份类应用（网络/系统扩展或后台服务必须在本机注册）"
        }
        if bid == "com.apple.dt.xcode" {
            return "是 Xcode（工具链/模拟器/硬链接/海量小文件，NAS 上不可靠）"
        }
        if bidHas(["com.jetbrains.", "com.google.android.studio",
                   "org.eclipse", "com.sublimetext", "dev.zed.zed"])
            || nameHas(["android studio", "intellij", "pycharm",
                        "webstorm", "goland", "clion", "rider", "eclipse"]) {
            return "是大型 IDE（索引/文件监听/锁文件在 SMB 上不可靠）"
        }
        if bidHas(["org.mozilla.firefox", "com.brave.browser",
                   "company.thebrowser", "com.vivaldi", "com.operasoftware",
                   "com.google.chrome", "com.arc", "org.torproject.torbrowser"])
            || nameHas(["firefox", "brave browser", "vivaldi", "opera"]) {
            return "是浏览器（Chromium/自更新/沙盒进程在网络盘上会崩或更新失败）"
        }
        if bidHas(["com.valvesoftware.steam", "com.epicgames",
                   "net.battle", "com.blizzard", "com.riotgames",
                   "com.ea.", "com.ubisoft", "com.gog.galaxy",
                   "com.roblox", "com.mojang"])
            || nameHas(["steam", "epic games", "battle.net", "riot client"]) {
            return "是游戏启动器/反作弊类应用（自更新/反作弊/锁文件要求本机盘）"
        }
        if bidHas(["com.zoom.", "us.zoom", "com.cisco.webex",
                   "com.webex", "com.gotomeeting", "com.logmein"])
            || nameHas(["zoom", "webex"]) {
            return "是会议类应用（虚拟摄像头/特权助手/自更新按本机路径注册）"
        }
        if bidHas(["com.1password", "com.agilebits", "com.bitwarden",
                   "com.dashlane", "com.lastpass", "com.keeper"])
            || nameHas(["1password", "bitwarden", "dashlane", "lastpass"]) {
            return "是密码管理器（浏览器原生消息/Safari 扩展按本机路径注册）"
        }
        if bidHas(["com.getdropbox", "com.google.drive",
                   "com.google.googledrive", "com.box.desktop",
                   "com.baidu.netdisk", "com.alibaba.aliyundrive",
                   "com.alicloud", "com.tencent.weiyun", "com.pcloud"])
            || nameHas(["dropbox", "google drive", "onedrive",
                        "百度网盘", "阿里云盘"]) {
            return "是云同步类应用（FileProvider 扩展/同步引擎按本机路径注册）"
        }
        if bidHas(["com.codeweavers.crossover",
                   "com.isaacmarovitz.whisky", "com.portingkit"])
            || nameHas(["crossover", "whisky", "porting kit"]) {
            return "是 Wine 类应用（大小写/符号链接/扩展属性在 SMB 上会坏）"
        }
        if bidHas(["com.blackmagic-design.davinciresolve", "com.avid.",
                   "com.steinberg.", "com.native-instruments.",
                   "com.ilok.", "com.paceap", "com.apple.finalcut",
                   "com.apple.logic10", "com.apple.motion",
                   "com.apple.compressor"])
            || nameHas(["davinci resolve", "pro tools", "cubase"]) {
            return "是专业音视频/授权类应用（特权助手/插件/授权服务按本机路径注册）"
        }
        // Structural: things launchd/PlugInKit must register locally.
        func dirNonEmpty(_ rel: String) -> Bool {
            let d = path + rel
            return ((try? fm.contentsOfDirectory(atPath: d)) ?? [])
                .contains { !$0.hasPrefix(".") }
        }
        if dirNonEmpty("/Contents/Library/SystemExtensions") {
            return "带系统扩展（苹果要求宿主应用必须在 Applications 文件夹才能激活）"
        }
        if dirNonEmpty("/Contents/Library/LaunchDaemons")
            || dirNonEmpty("/Contents/Library/PrivilegedHelperTools") {
            return "带后台守护进程/特权助手（开机时 NAS 可能没挂载，launchd/TCC 会拒）"
        }
        if dirNonEmpty("/Contents/Library/LaunchAgents")
            || dirNonEmpty("/Contents/Library/LoginItems") {
            return "带登录启动项/后台代理（登录时 NAS 可能没挂载，启动会失败）"
        }
        if dirNonEmpty("/Contents/XPCServices") {
            return "带 XPC 服务（launchd 从网络盘启动服务会被 TCC 网络卷规则拒）"
        }
        for rel in ["/Contents/PlugIns", "/Contents/Extensions"] {
            let items = (try? fm.contentsOfDirectory(atPath: path + rel)) ?? []
            if let appex = items.first(where: { $0.hasSuffix(".appex") }) {
                return "带应用扩展 \(appex)（Finder/快速查看/小组件/FileProvider/Safari 等扩展从网络盘注册不可靠，功能会静默失效）"
            }
            if items.contains(where: { $0.hasSuffix(".kext") }) {
                return "带内核扩展（必须在本机注册加载）"
            }
        }
        if dirNonEmpty("/Contents/Library/Spotlight")
            || dirNonEmpty("/Contents/Library/QuickLook")
            || dirNonEmpty("/Contents/Library/PreferencePanes")
            || dirNonEmpty("/Contents/Library/ScreenSavers")
            || dirNonEmpty("/Contents/Library/Audio/Plug-Ins")
            || dirNonEmpty("/Contents/Library/Input Methods") {
            return "带 Spotlight/快速查看/偏好设置/屏保/音频插件/输入法组件（必须在本机注册）"
        }
        if exists(path + "/Contents/Wrapper")
            || exists(path + "/Contents/iOSSupport") {
            return "是 iOS/Catalyst 包装应用（沙盒与收据校验在网络盘上不可靠）"
        }
        if let info = infoPlist(ofApp: path),
           info["InputMethodConnectionName"] != nil
            || info["ComponentInputModeDict"] != nil
            || info["TISInputSourceID"] != nil {
            return "是输入法（必须装在本机输入法目录）"
        }
        // One walk over the bundle: Chromium markers, anti-cheat/
        // license markers, nested helper apps, and everything SMB
        // cannot faithfully store.
        var nestedApps: [String] = []
        var fsProblem: String? = nil
        var dirNames: [String: [String: String]] = [:]
        let destPrefix = destFolder.isEmpty ? ""
            : destFolder + "/" + name + ".app"
        if let en = fm.enumerator(at: URL(fileURLWithPath: path),
                                  includingPropertiesForKeys: nil) {
            for case let url as URL in en {
                let p = url.path
                let base = url.lastPathComponent
                let lower = base.lowercased()
                let rel = String(p.dropFirst(path.count))
                if base == "icudtl.dat",
                   !p.contains("FlutterMacOS.framework") {
                    return "是 Electron/Chromium 类应用（Chromium 从网络盘启动会报 icudtl.dat not found 并直接崩溃，官方不支持从网络存储运行）"
                }
                if base == "app.asar" || base == "libcef.dylib"
                    || lower.hasPrefix("electron framework")
                    || lower.hasPrefix("chromium embedded framework")
                    || lower == "nwjs framework.framework"
                    || lower.hasPrefix("nw.js") {
                    return "是 Electron/Chromium/CEF 类应用（从网络盘启动会直接崩溃，官方不支持从网络存储运行）"
                }
                if lower.contains("easyanticheat")
                    || lower.contains("battleye")
                    || lower.contains("denuvo")
                    || lower.contains("paceap")
                    || lower.contains("ilok")
                    || lower.contains("codemeter") {
                    return "带反作弊/授权组件 \(base)（要求本机盘校验）"
                }
                if base.hasSuffix(".kext") {
                    return "带内核扩展 \(base)（必须在本机注册加载）"
                }
                if base.hasSuffix(".appex"), rel.contains("/PlugIns/")
                    || rel.contains("/Extensions/") {
                    return "带应用扩展 \(base)（从网络盘注册不可靠，功能会静默失效）"
                }
                if base.hasSuffix(".app"), p != path {
                    nestedApps.append(p)
                }
                if fsProblem == nil {
                    let parent = (p as NSString).deletingLastPathComponent
                    var seen = dirNames[parent] ?? [:]
                    if let prev = seen[lower], prev != base {
                        fsProblem = "包内有大小写冲突的文件名（\(prev) / \(base)），SMB 上会互相覆盖"
                    }
                    seen[lower] = base
                    dirNames[parent] = seen
                    let reserved: Set<String> = ["con", "prn", "aux", "nul",
                        "com1", "com2", "com3", "com4", "com5", "com6",
                        "com7", "com8", "com9", "lpt1", "lpt2", "lpt3",
                        "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9"]
                    let stem = (base as NSString).deletingPathExtension
                        .lowercased()
                    if base.contains(where: { ":*?\"<>|\\".contains($0) })
                        || base.hasSuffix(".") || base.hasSuffix(" ")
                        || reserved.contains(stem)
                        || base.utf8.count > 255 {
                        fsProblem = "包内有 SMB 存不了的文件名（\(base)），拷过去会改名或失败"
                    }
                    var st = stat()
                    if lstat(p, &st) == 0 {
                        if st.st_mode & 0o6000 != 0 {
                            fsProblem = "包内有 setuid/setgid 文件（\(base)），SMB 上权限位会丢、助手会失效"
                        } else if (st.st_mode & S_IFMT) == S_IFREG,
                                  st.st_nlink > 1 {
                            fsProblem = "包内有硬链接文件（\(base)），SMB 拷贝后硬链接关系会断"
                        } else if (st.st_mode & S_IFMT) == S_IFLNK,
                                  let t = linkTarget(p),
                                  t.hasPrefix(path + "/")
                                    || t.hasPrefix("/Applications/"
                                                   + name + ".app/") {
                            fsProblem = "包内有指向自身绝对路径的符号链接（\(base)），搬到 NAS 后会断"
                        }
                    }
                    if fsProblem == nil {
                        // listxattr returns NUL-separated names:
                        // String(cString:) would see only the first
                        // name and miss a later ResourceFork. Size
                        // the buffer from the probe call (grow on
                        // ERANGE if names appeared meanwhile), then
                        // split on NUL and match each name exactly.
                        let need = listxattr(p, nil, 0, XATTR_NOFOLLOW)
                        if need > 0 {
                            var buf = [CChar](repeating: 0,
                                              count: Int(need))
                            var n = listxattr(p, &buf, buf.count,
                                              XATTR_NOFOLLOW)
                            while n < 0 && errno == ERANGE
                                    && buf.count < 1 << 20 {
                                buf = [CChar](repeating: 0,
                                              count: buf.count * 2 + 64)
                                n = listxattr(p, &buf, buf.count,
                                              XATTR_NOFOLLOW)
                            }
                            if n > 0 {
                                let names = buf[..<Int(n)]
                                    .split(separator: 0)
                                    .map { String(bytes: $0.map {
                                               UInt8(bitPattern: $0) },
                                           encoding: .utf8) ?? "" }
                                if names.contains(
                                       "com.apple.ResourceFork") {
                                    fsProblem = "包内文件带资源叉（\(base)），SMB 存不了、拷过去会丢"
                                }
                            }
                        }
                    }
                    if fsProblem == nil, !destPrefix.isEmpty,
                       (destPrefix + rel).utf8.count > 1000 {
                        fsProblem = "包内路径太深，迁到 NAS 后超过系统路径长度上限"
                    }
                }
            }
        }
        if let fsProblem { return fsProblem }
        // Rosetta: main app or any nested helper app Intel-only.
        if isRosettaOnlyApp(path) {
            return "是 Intel 版应用（靠 Rosetta 转译运行，从网络盘启动会加载界面资源失败并直接崩溃，Transmit 实测如此）"
        }
        for nested in nestedApps where isRosettaOnlyApp(nested) {
            return "内含 Intel 版助手应用 \((nested as NSString).lastPathComponent)（靠 Rosetta 转译，从网络盘启动会崩溃）"
        }
        // Entitlements + signature class (see audit note above).
        let (_, entOut) = run("/usr/bin/codesign",
                              ["-d", "--entitlements", ":-", path])
        for key in ["system-extension.install",
                    "networking.networkextension", "developer.driverkit",
                    "endpoint-security", "developer.fskit",
                    "security.virtualization", "security.hypervisor",
                    "fileprovider"] where entOut.contains(key) {
            return "带受限权限 \(key)（系统/网络/驱动/虚拟化扩展必须在本机注册）"
        }
        let (signCode, signOut) = run("/usr/bin/codesign", ["-dvv", path])
        if !exists(path + "/Contents/_CodeSignature/CodeResources")
            || signCode != 0 || signOut.contains("code object is not signed")
            || signOut.contains("not signed at all") {
            return "没有有效代码签名（网络盘上签名校验更严，会被系统直接杀掉）"
        }
        let hardened = signOut.contains("(runtime")
            || signOut.contains(",runtime")
            || signOut.contains("library-validation")
            || signOut.contains("(restrict")
            || signOut.contains(",restrict")
        if hardened,
           !entOut.contains("disable-library-validation"),
           !entOut.contains("hardened-process") {
            return "是强化运行时签名应用（实测 Keka/MediaInfo/PlayCover/FinderRight/Blackmagic/Spark 本体放 NAS 打开即被系统以 Code Signature Invalid 杀掉，签名校验在 SMB 上过不了）"
        }
        return nil
    }
    /// Electron/Chromium/CEF app: bundle contains the Electron or
    /// Chromium framework (or app.asar / icudtl.dat outside the
    /// Flutter framework, whose icudtl.dat is Flutter's own ICU).
    /// Such apps CANNOT run with the bundle on a network volume:
    /// Chromium locates icudtl.dat through the framework bundle
    /// and fails on SMB/NFS with "icudtl.dat not found in bundle"
    /// then SIGTRAP at launch (verified 2026-12-20, ZCode on NAS
    /// SMB; Electron upstream issue 42624: running from network
    /// storage unsupported). Data folders on the NAS are fine.
    static func isElectronOrChromiumApp(_ path: String) -> Bool {
        let fm = FileManager.default
        let fw = (try? fm.contentsOfDirectory(
            atPath: path + "/Contents/Frameworks")) ?? []
        if fw.contains(where: {
            let l = $0.lowercased()
            return l.hasPrefix("electron") || l.hasPrefix("chromium")
                || l.contains("cef")
        }) { return true }
        if exists(path + "/Contents/Resources/app.asar") { return true }
        if let en = fm.enumerator(at: URL(fileURLWithPath: path),
                                  includingPropertiesForKeys: nil) {
            for case let url as URL in en
            where url.lastPathComponent == "icudtl.dat"
                && !url.path.contains("FlutterMacOS.framework") {
                return true
            }
        }
        return false
    }
    static func electronNetworkBlockMessage(_ name: String) -> String {
        "\(name) 是 Electron/Chromium 应用，应用本体不能放 NAS/SMB 网络盘："
        + "Chromium 从网络盘启动会报 icudtl.dat not found 并直接崩溃（官方不支持从网络存储运行）。"
        + "已拦截，整组未动，没有丢数据。数据可以单独迁到 NAS；应用本体请留本机，或迁到 USB 外置盘（APFS）。"
    }
    /// Keep error output short: a failed ditto of a big app prints one
    /// line per file (thousands), which floods the log.
    static func shortError(_ out: String) -> String {
        let lines = out.split(separator: "\n", omittingEmptySubsequences: true)
        if lines.count <= 5 { return out }
        return lines.prefix(5).joined(separator: "\n")
            + "\n…（共 \(lines.count) 行错误，已省略）"
    }
    static func dittoCopy(from src: String, to dst: String) -> (Bool, String) {
        // SMB/NAS volumes cannot store macOS extended attributes /
        // ACLs / resource forks: plain ditto then fails EVERY file
        // with "Operation not permitted" (.BC.T_* temp files) and
        // copies nothing (verified 2026-12-20, ZCode -> NAS SMB;
        // not a speed problem). On network volumes skip those
        // attributes up front; file contents, permissions,
        // symlinks and code signatures are preserved.
        if isNetworkPath(dst) {
            let (code, out) = run("/usr/bin/ditto",
                ["--noextattr", "--noacl", "--norsrc", "--noqtn", src, dst])
            if code == 0 && exists(dst) {
                return (true, "网络盘复制完成（SMB 不支持扩展属性，已跳过）")
            }
            _ = removeItem(dst)
            return (false, shortError(out))
        }
        let (code, out) = run("/usr/bin/ditto", [src, dst])
        if code == 0 && exists(dst) { return (true, out) }
        // TCC protects container metadata (.com.apple.containermanagerd
        // .metadata.plist) from non-Full-Disk-Access apps: ditto into
        // ~/Library/Containers fails "Operation not permitted" even
        // though the same copy works in Terminal. Retry once with
        // administrator privileges (one password prompt) so the
        // metadata is preserved exactly, never dropped.
        _ = removeItem(dst)
        // No-password route first: copy everything except the
        // protected metadata file; containermanagerd rebuilds it
        // when the app next launches, Data/ is untouched.
        if exists(src + "/.com.apple.containermanagerd.metadata.plist") {
            try? FileManager.default.createDirectory(
                atPath: dst, withIntermediateDirectories: true)
            let (rc, rout) = run("/usr/bin/rsync",
                ["-aE", "--exclude=.com.apple.containermanagerd.metadata.plist",
                 src + "/", dst + "/"])
            if rc == 0 && exists(dst) {
                return (true, "容器 metadata 系统不让复制，已跳过，系统会自动重建")
            }
            _ = removeItem(dst)
            _ = rout
        }
        // Only permission/TCC failures justify a password prompt.
        // Disk-full, missing source, I/O errors etc. must fail
        // plainly (and roll back) without popping a prompt the
        // user cannot act on.
        let lower = out.lowercased()
        let permissionFailure = lower.contains("operation not permitted")
            || lower.contains("permission denied")
            || lower.contains("not permitted")
            || isInContainers(src) || isInContainers(dst)
        guard permissionFailure else {
            return (false, shortError(out))
        }
        let script = "/usr/bin/ditto " + shellQuote(src) + " " + shellQuote(dst)
            + " && chown -R " + shellQuote(NSUserName()) + " " + shellQuote(dst)
        let (ok, msg) = adminShell(script)
        if ok && exists(dst) { return (true, "管理员权限复制完成") }
        return (false, shortError(out.isEmpty ? msg : out))
    }
    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    /// Lexically standardized absolute path (collapses "." and ".."
    /// without touching the filesystem), no trailing slash.
    static func standardized(_ path: String) -> String {
        var r = (path as NSString).standardizingPath
        while r.count > 1 && r.hasSuffix("/") { r = String(r.dropLast()) }
        return r
    }
    /// Resolve symlinks even when the tail of `path` does not exist
    /// yet: resolvingSymlinksInPath alone leaves a nonexistent path
    /// untouched, so <folder>/<link-to-outside>/new-file would look
    /// contained. Walk up to the longest existing prefix (lstat, so
    /// a broken symlink still counts), resolve that prefix, then
    /// re-attach the nonexistent remainder and standardize — ".."
    /// in the remainder then collapses against the RESOLVED prefix,
    /// matching kernel semantics. A symlink prefix (broken or not)
    /// is followed manually for the same reason. Depth-capped
    /// against symlink cycles.
    static func resolvedPath(_ path: String, depth: Int = 0) -> String {
        if depth > 40 { return standardized(path) }
        var probe = path
        if !probe.hasPrefix("/") {
            probe = FileManager.default.currentDirectoryPath + "/" + probe
        }
        while probe.count > 1 && probe.hasSuffix("/") {
            probe = String(probe.dropLast())
        }
        var rest: [String] = []
        while probe != "/" {
            var st = stat()
            if lstat(probe, &st) == 0 { break }
            rest.insert((probe as NSString).lastPathComponent, at: 0)
            probe = (probe as NSString).deletingLastPathComponent
            if probe.isEmpty { probe = "/"; break }
        }
        if let dest = linkTarget(probe) {
            let parent = (probe as NSString).deletingLastPathComponent
            let target = dest.hasPrefix("/") ? dest : parent + "/" + dest
            let joined = rest.isEmpty ? target
                : target + "/" + rest.joined(separator: "/")
            return resolvedPath(joined, depth: depth + 1)
        }
        let resolved = (probe as NSString).resolvingSymlinksInPath
        if rest.isEmpty { return standardized(resolved) }
        let base = resolved == "/" ? "" : resolved
        return standardized(base + "/" + rest.joined(separator: "/"))
    }
    /// True when `path` is strictly inside `folder` (boundary-safe:
    /// /Volumes/Disk/AppDataEvil is NOT inside /Volumes/Disk/AppData).
    /// Symlinks are resolved on both sides first (including the
    /// existing prefix of a not-yet-created path), so a link inside
    /// the folder pointing outside (or a folder that is itself a
    /// link) cannot bypass the containment check.
    static func isPath(_ path: String, inside folder: String) -> Bool {
        let p = resolvedPath(path)
        let f = resolvedPath(folder)
        return p.hasPrefix(f + "/")
    }
    /// One safe path component from an app display name. A name with
    /// "/" or ".." must never nest or escape the data folder.
    static func safeComponent(_ name: String) -> String {
        var r = name.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespaces)
        while r.hasPrefix(".") { r = String(r.dropFirst()) }
        return r.isEmpty ? "App" : r
    }
    /// Paths Papack must never remove/trash/replace, whatever a
    /// record or marker claims: roots, system dirs, the home folder
    /// and its Library, whole volumes, /Applications itself, and
    /// the standard user folders (Documents/Desktop/Downloads/
    /// Pictures/Music/Movies) themselves. Exact match only: files
    /// inside those folders are unaffected.
    static func isDangerousRemovalPath(_ path: String) -> Bool {
        let p = standardized(path)
        let home = NSHomeDirectory()
        let banned: Set<String> = ["/", "/Applications", "/System", "/Library",
            "/Users", "/Volumes", "/private", "/etc", "/var", "/tmp",
            home, home + "/Library", home + "/Applications",
            home + "/Documents", home + "/Desktop", home + "/Downloads",
            home + "/Pictures", home + "/Music", home + "/Movies",
            home + "/Library/Containers", home + "/Library/Group Containers",
            home + "/Library/Application Support", home + "/Library/Caches",
            home + "/Library/Logs", home + "/Library/WebKit",
            home + "/Library/HTTPStorages",
            home + "/Library/Saved Application State",
            home + "/Library/Preferences"]
        if banned.contains(p) { return true }
        // A whole mounted volume (/Volumes/<name>) is never a target.
        let comps = p.split(separator: "/")
        if comps.count == 2 && comps[0] == "Volumes" { return true }
        if p.hasPrefix("/System/") { return true }
        // macOS spellings that exact-match above cannot see: /etc,
        // /var and /tmp are symlinks into /private, and
        // standardizingPath does not resolve mid-path links, so a
        // forged marker written as /private/etc (or /usr, /bin, ...)
        // would slip past the exact-match set and reach the rm -rf
        // fallback. Ban the whole system directory families. User
        // temp areas (/private/tmp, /private/var/folders) stay
        // allowed: cleanup legitimately trashes files there.
        if p == "/usr" || p == "/bin" || p == "/sbin" || p == "/opt"
            || p == "/etc" || p == "/dev" || p == "/cores" { return true }
        let bannedPrefixes = ["/usr/", "/bin/", "/sbin/", "/opt/",
                              "/etc/", "/dev/",
                              "/private/etc", "/private/usr",
                              "/private/bin", "/private/sbin",
                              "/private/opt", "/private/var/db",
                              "/private/var/root"]
        if bannedPrefixes.contains(where: { p.hasPrefix($0) }) { return true }
        return false
    }
    /// Streaming SHA-256 of a regular file, nil when unreadable.
    static func sha256(ofFile path: String) -> String? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        var hasher = SHA256()
        while true {
            let chunk = fh.readData(ofLength: 1 << 20)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
    /// Sampled content check after a copy: file count + size can
    /// hide same-size corruption. Small trees hash every file;
    /// large trees hash the largest files plus an even spread,
    /// each file by head/middle/tail chunks when huge, so a
    /// multi-GB app does not get fully re-read. Symlinks skipped
    /// (count check covers them). Unreadable sampled file = fail.
    static func sampledContentMatches(_ src: String, _ dst: String) -> Bool {
        func files(_ root: String) -> [(rel: String, size: Int64)] {
            let fm = FileManager.default
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root, isDirectory: &isDir) else { return [] }
            if !isDir.boolValue {
                let sz = ((try? fm.attributesOfItem(atPath: root))?[.size] as? NSNumber)?.int64Value ?? 0
                return [("", sz)]
            }
            var out: [(String, Int64)] = []
            let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
            if let en = fm.enumerator(at: URL(fileURLWithPath: root),
                                      includingPropertiesForKeys: keys) {
                for case let f as URL in en {
                    guard let v = try? f.resourceValues(forKeys: Set(keys)),
                          v.isRegularFile == true, v.isSymbolicLink != true
                    else { continue }
                    // Enumerator may resolve /tmp -> /private/tmp;
                    // compare standardized paths or rel is garbage.
                    let rootStd = URL(fileURLWithPath: root).standardizedFileURL.path
                    let fStd = f.standardizedFileURL.path
                    guard fStd.hasPrefix(rootStd) else { continue }
                    out.append((String(fStd.dropFirst(rootStd.count)), Int64(v.fileSize ?? 0)))
                }
            }
            return out.sorted { $0.0 < $1.0 }
        }
        func sampleHash(_ path: String, size: Int64) -> String? {
            guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
            defer { try? fh.close() }
            var hasher = SHA256()
            hasher.update(data: Data("\(size)".utf8))
            let chunk: UInt64 = 1 << 20
            if size <= Int64(chunk) * 3 {
                while true {
                    let d = fh.readData(ofLength: Int(chunk))
                    if d.isEmpty { break }
                    hasher.update(data: d)
                }
            } else {
                for off in [UInt64(0), UInt64(size) / 2 - chunk / 2, UInt64(size) - chunk] {
                    fh.seek(toFileOffset: off)
                    hasher.update(data: fh.readData(ofLength: Int(chunk)))
                }
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
        let srcFiles = files(src)
        if srcFiles.isEmpty { return true }
        let total = srcFiles.reduce(Int64(0)) { $0 + $1.size }
        var picks: [(rel: String, size: Int64)]
        if total <= 128 * 1024 * 1024 || srcFiles.count <= 32 {
            picks = srcFiles
        } else {
            var chosen = Set<String>()
            picks = []
            for f in srcFiles.sorted(by: { $0.size > $1.size }).prefix(8) {
                if chosen.insert(f.rel).inserted { picks.append(f) }
            }
            let step = max(1, srcFiles.count / 24)
            var i = 0
            while i < srcFiles.count {
                let f = srcFiles[i]
                if chosen.insert(f.rel).inserted { picks.append(f) }
                i += step
            }
        }
        for f in picks {
            let sPath = f.rel.isEmpty ? src : src + f.rel
            let dPath = f.rel.isEmpty ? dst : dst + f.rel
            guard let sh = sampleHash(sPath, size: f.size),
                  let dh = sampleHash(dPath, size: f.size), sh == dh
            else { return false }
        }
        return true
    }
    /// Remove `path` and replace with symlink to `target`. Uses admin prompt if needed.
    /// Returns (success, message). On failure the original is left in place when possible.
    static func replaceWithSymlink(path: String, target: String) -> (Bool, String) {
        let result = replaceWithSymlinkInner(path: path, target: target)
        if result.0 && target.hasSuffix(".app") {
            refreshAppRegistration([path, target])
        }
        return result
    }
    private static func replaceWithSymlinkInner(path: String, target: String) -> (Bool, String) {
        if isDangerousRemovalPath(path) {
            return (false, "拒绝替换受保护路径 \(path)")
        }
        let fm = FileManager.default
        // Never delete the original before the link exists: move it
        // to a unique sibling temp name first, create the link, and
        // only then delete the temp. If link creation fails, move
        // the original back exactly. Same discipline on the admin
        // route (one script: mv, ln, rm temp; on ln failure remove
        // the partial link and mv the original back).
        let tmp = path + ".papack-replacing-"
            + String(UUID().uuidString.prefix(8))
        func adminReplace() -> (Bool, String) {
            if !exists(path) && !isSymlink(path) {
                let (ok, msg) = adminShell(
                    "ln -s \(shellQuote(target)) \(shellQuote(path))")
                return ok && isSymlink(path)
                    ? (true, "管理员创建链接")
                    : (false, "管理员创建链接未完成: \(msg)")
            }
            let script = "if mv \(shellQuote(path)) \(shellQuote(tmp)); then "
                + "if ln -s \(shellQuote(target)) \(shellQuote(path)); then "
                + "rm -rf \(shellQuote(tmp)); "
                + "else rm -rf \(shellQuote(path)); "
                + "mv \(shellQuote(tmp)) \(shellQuote(path)); exit 1; fi; "
                + "else exit 1; fi"
            let (ok, msg) = adminShell(script)
            if ok && isSymlink(path) { return (true, "管理员权限完成") }
            if exists(tmp) || isSymlink(tmp) {
                return (false, "管理员替换未完成，原件保留在 \(tmp): \(msg)")
            }
            return (false, "需要管理员权限且未完成（可能取消了密码框），原件未动: \(msg)")
        }
        if !exists(path) && !isSymlink(path) {
            if (try? fm.createSymbolicLink(atPath: path,
                    withDestinationPath: target)) != nil {
                return (true, "")
            }
            return adminReplace()
        }
        if fm.isDeletableFile(atPath: path) {
            do {
                try fm.moveItem(atPath: path, toPath: tmp)
            } catch {
                // Deletable on paper but TCC refused the move (e.g.
                // a real folder inside ~/Library/Containers): the
                // original is untouched; one admin command does
                // the same mv/link/rm-temp sequence. Container
                // paths stay no-prompt: admin cannot beat TCC
                // there either (FDA is the fix, asked up front).
                if exists(path) || isSymlink(path) {
                    if isInContainers(path) {
                        return (false, error.localizedDescription)
                    }
                    return adminReplace()
                }
                return (false, error.localizedDescription)
            }
            do {
                try fm.createSymbolicLink(atPath: path,
                                          withDestinationPath: target)
            } catch {
                // Link failed: remove any partial link and move the
                // original back exactly.
                _ = try? fm.removeItem(atPath: path)
                if (try? fm.moveItem(atPath: tmp, toPath: path)) != nil {
                    return (false, "链接创建失败，原件已还原: "
                            + error.localizedDescription)
                }
                return (false, "链接创建失败且原件还原失败，原件保留在 \(tmp): "
                        + error.localizedDescription)
            }
            if removeItem(tmp) { return (true, "") }
            // Root-owned contents inside a user-deletable bundle:
            // one admin rm for the temp (never for container paths,
            // where admin cannot beat TCC).
            if !isInContainers(tmp),
               adminShell("rm -rf \(shellQuote(tmp))").0,
               !exists(tmp), !isSymlink(tmp) { return (true, "") }
            // Link is in place and correct; only temp cleanup
            // failed. Report success with the temp path rather
            // than failing an operation that actually completed.
            return (true, "链接已建，临时原件未能删除: \(tmp)")
        }
        // Not deletable by user (e.g. App Store app owned by root).
        return adminReplace()
    }
    static func adminShell(_ script: String) -> (Bool, String) {
        // Pass the shell script as an argv item instead of embedding
        // it in an AppleScript string literal: paths containing
        // backslashes, quotes or newlines cannot break out of the
        // quoting (the old escape-based form mangled backslashes).
        let (code, out) = run("/usr/bin/osascript", [
            "-e", "on run argv",
            "-e", "do shell script (item 1 of argv) with administrator privileges",
            "-e", "end run", "--", script])
        return (code == 0, out.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    /// Full Disk Access check: TCC.db is only readable with FDA.
    /// Without it, macOS refuses ANY change inside
    /// ~/Library/Containers (remove/rename/trash symlink, even as
    /// root via admin prompt -- verified 2026-12-19), so container
    /// data migrate/restore must ask for FDA up front instead of
    /// copying everything and failing at the swap.
    static func hasFullDiskAccess() -> Bool {
        // macOS 27: the per-user TCC.db path no longer exists, so
        // probing only it always returned false even with FDA granted
        // (Draw Things restore 2026-12-19). Probe several FDA-only
        // files; any one opening proves FDA. ENOENT is not evidence
        // either way, EPERM is evidence against.
        let home = NSHomeDirectory()
        let paths = [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            home + "/Library/Application Support/com.apple.TCC/TCC.db",
            home + "/Library/Safari/Bookmarks.plist",
        ]
        for path in paths {
            let fd = open(path, O_RDONLY)
            if fd >= 0 { close(fd); return true }
        }
        return false
    }
    static func isInContainers(_ path: String) -> Bool {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/Library/Containers/")
            || path.hasPrefix(home + "/Library/Group Containers/")
    }
    static func openFullDiskAccessSettings() {
        if let url = URL(string:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
    static func cleanupFullDiskAccessNotice() -> String {
        """
        一键清理需要先给 Papack「完全磁盘访问」权限，才能扫全（只授权一次，之后不用再设）
        没授权也能扫普通缓存，但沙盒/共享容器缓存、信息、邮件下载、Safari 等位置扫不全、也删不掉
        1. 系统设置 → 隐私与安全性 → 完全磁盘访问
        2. 点「+」添加 Papack（在「应用程序」里），并打开它的开关
        3. 列表里已有 Papack 但仍扫不全：先选中点「−」移除，再点「+」重新添加并打开开关（只关开开关有时不刷新授权）
        4. 若弹出「绕过系统保护」，点它，并把每一项都点「好」，最后点「打开完全磁盘访问」
        5. 授权后退出并重新打开 Papack，再进一键清理点「扫描可清理数据」
        """
    }
    /// Step-by-step FDA guidance shown BEFORE the first container
    /// data migrate/restore attempt (not after a failure).
    static func fullDiskAccessNotice(action: String) -> String {
        """
        \(action)需要先给 Papack「完全磁盘访问」权限（只授权一次，之后不用再设）
        1. 系统设置 → 隐私与安全性 → 完全磁盘访问
        2. 点「+」添加 Papack（在「应用程序」里），并打开它的开关
        3. 列表里已有 Papack 但仍失败：先选中点「−」移除，再点「+」重新添加并打开开关（只关开开关有时不刷新授权）
        4. 若弹出「绕过系统保护」，点它，并把每一项都点「好」，最后点「打开完全磁盘访问」
        5. 授权后退出并重新打开 Papack，再点一次\(action)
        原件、链接与外置数据都未动，没有丢数据
        """
    }
    /// (regular-file + symlink count, summed logical file size).
    /// Logical size, not allocated: the two sides of a network ->
    /// local backup allocate differently for identical content.
    static func fileCountAndLogicalSize(_ path: String) -> (Int, Int64) {
        let fm = FileManager.default
        if isSymlink(path) { return (1, 0) }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir)
        else { return (0, 0) }
        if !isDir.boolValue {
            let size = ((try? fm.attributesOfItem(atPath: path))?[
                .size] as? NSNumber)?.int64Value ?? 0
            return (1, size)
        }
        var count = 0
        var total: Int64 = 0
        let keys: [URLResourceKey] = [.isRegularFileKey,
            .isSymbolicLinkKey, .fileSizeKey]
        if let en = fm.enumerator(at: URL(fileURLWithPath: path),
                                  includingPropertiesForKeys: keys) {
            for case let f as URL in en {
                guard let v = try? f.resourceValues(forKeys: Set(keys))
                else { continue }
                if v.isSymbolicLink == true {
                    count += 1
                } else if v.isRegularFile == true {
                    count += 1
                    total += Int64(v.fileSize ?? 0)
                }
            }
        }
        return (count, total)
    }
    /// Move to Trash (recoverable). Never falls back to rm.
    /// Network volumes (SMB/NAS) have NO Trash: trashItem there
    /// always fails "volume doesn't have one", which wedged
    /// double-copy merges forever (2026-12-20 Transmit
    /// binarycookies: local newer file could never replace the
    /// older NAS copy because the older copy could not be
    /// trashed; both sides intact, every retry failed the same).
    /// Fallback, still recoverable: copy the item into a local
    /// staging backup under Application Support/Papack/
    /// trash-backups, verify the copy exists, only then remove
    /// the network original. Copy failure leaves original intact.
    static func trashItem(_ path: String) -> (Bool, String) {
        if isDangerousRemovalPath(path) {
            return (false, "拒绝删除受保护路径 \(path)")
        }
        if !exists(path) && !isSymlink(path) { return (true, "") }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            if !exists(path) && !isSymlink(path) { return (true, "") }
            throw NSError(domain: "Papack", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "移入废纸篓后原件仍在"])
        } catch {
            // A symlink itself holds no data: removing the link
            // never touches its target.
            if isSymlink(path) {
                return removeItem(path)
                    ? (true, "链接已移除（目标未动）")
                    : (false, error.localizedDescription)
            }
            guard isNetworkPath(path) else {
                return (false, error.localizedDescription)
            }
            let fm = FileManager.default
            let staging = NSHomeDirectory()
                + "/Library/Application Support/Papack/trash-backups"
            do {
                try fm.createDirectory(atPath: staging,
                                       withIntermediateDirectories: true)
            } catch {
                return (false, "网络盘无废纸篓，本地备份目录创建失败: \(error.localizedDescription)")
            }
            // Verify the backup by file count + logical size, not
            // allocated size: SMB allocated figures are block-
            // rounded/inflated and a local APFS copy (clones,
            // compression) legitimately allocates less, so an
            // allocated >= 100% check false-fails complete copies.
            let (srcCount, size) = fileCountAndLogicalSize(path)
            let free = freeSpace(at: NSHomeDirectory())
            if free > 0 && size > free {
                return (false, "网络盘无废纸篓，本地空间不足备份旧份（需 \(fmtSize(size))，剩 \(fmtSize(free))），原件未动")
            }
            let df = DateFormatter()
            df.dateFormat = "yyyyMMdd-HHmmss"
            let dest = staging + "/" + df.string(from: Date()) + "-"
                + String(UUID().uuidString.prefix(8)) + "-"
                + (path as NSString).lastPathComponent
            let (copied, copyMsg) = dittoCopy(from: path, to: dest)
            let (destCount, destSize) = fileCountAndLogicalSize(dest)
            guard copied && exists(dest),
                  destCount >= srcCount && destSize >= size else {
                _ = removeItem(dest)
                return (false, "网络盘无废纸篓，旧份本地备份失败，原件未动: \(copyMsg)")
            }
            guard removeItem(path) else {
                return (false, "旧份已备份到 \(dest)，但网络盘原件移除失败，两边都在")
            }
            pruneTrashBackups(staging: staging, keeping: dest)
            return (true, "网络盘无废纸篓，旧份已备份到本机 \(dest)")
        }
    }
    /// Cap the network-trash staging backups: keep the newest 20
    /// and at most 2 GiB total, delete the oldest beyond that.
    /// Only Papack's own backup entries (yyyyMMdd-HHmmss-<8 hex>-
    /// <name>) directly inside trash-backups are ever deleted, and
    /// never the backup just created, even if it alone exceeds the
    /// size cap: it is the only recoverable copy of the item just
    /// removed. Pruning is best-effort and never fails the trash.
    private static func pruneTrashBackups(staging: String, keeping keep: String) {
        let maxCount = 20
        let maxBytes: Int64 = 2 * 1024 * 1024 * 1024
        let root = standardized(staging)
        guard root.hasSuffix("/Library/Application Support/Papack/trash-backups")
        else { return }
        let fm = FileManager.default
        func isBackupName(_ name: String) -> Bool {
            // 20261225-153428-1A2B3C4D-<original name>
            let chars = Array(name)
            guard chars.count > 25, chars[8] == "-", chars[15] == "-",
                  chars[24] == "-" else { return false }
            return chars[0..<8].allSatisfy(\.isNumber)
                && chars[9..<15].allSatisfy(\.isNumber)
                && chars[16..<24].allSatisfy(\.isHexDigit)
        }
        var entries: [(path: String, date: Date, size: Int64)] = []
        for name in (try? fm.contentsOfDirectory(atPath: root)) ?? []
        where isBackupName(name) {
            let p = root + "/" + name
            let date = (try? fm.attributesOfItem(atPath: p))?[
                .modificationDate] as? Date ?? .distantPast
            // A top-level symlink holds no data; never size (or
            // delete through) its target.
            let size = isSymlink(p) ? 0 : allocatedSize(p)
            entries.append((p, date, size))
        }
        entries.sort { $0.date < $1.date }  // oldest first
        var count = entries.count
        var total = entries.reduce(Int64(0)) { $0 + $1.size }
        for e in entries {
            if count <= maxCount && total <= maxBytes { break }
            if e.path == standardized(keep) { continue }
            if (try? fm.removeItem(atPath: e.path)) != nil
                || (!exists(e.path) && !isSymlink(e.path)) {
                count -= 1
                total -= e.size
            }
        }
    }
    static func removeItem(_ path: String) -> Bool {
        if isDangerousRemovalPath(path) { return false }
        // Nonexistent path is already removed: succeed silently, never
        // pop an admin prompt for it.
        if !exists(path) && !isSymlink(path) { return true }
        if (try? FileManager.default.removeItem(atPath: path)) != nil { return true }
        if !exists(path) && !isSymlink(path) { return true }
        // Admin rm only when plainly needed (not deletable by the user,
        // e.g. root-owned App Store bundle). A deletable path failing to
        // delete is not a permission problem; do not escalate.
        guard !FileManager.default.isDeletableFile(atPath: path) else { return false }
        return adminShell("rm -rf \(shellQuote(path))").0 && !exists(path) && !isSymlink(path)
    }
    /// True when the bundle's main executable exists on disk.
    static func executableExists(_ appPath: String) -> Bool {
        if let exe = Bundle(url: URL(fileURLWithPath: appPath))?.executableURL,
           exists(exe.path) { return true }
        let info = Bundle(url: URL(fileURLWithPath: appPath))?.infoDictionary
        if let name = info?["CFBundleExecutable"] as? String, !name.isEmpty {
            return exists(appPath + "/Contents/MacOS/" + name)
        }
        return false
    }
    /// Available bytes, or nil when truly unreadable.
    /// SMB/NAS volumes report volumeAvailableCapacityForImportantUsage
    /// as 0 (non-nil) while volumeAvailableCapacity is correct, so a
    /// plain ?? fallback never fires: take the larger readable value,
    /// then confirm a genuine 0 (full disk) via statfs.
    static func availableCapacity(at path: String) -> Int64? {
        let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey])
        let cands = [v?.volumeAvailableCapacityForImportantUsage,
                     v?.volumeAvailableCapacity.map(Int64.init)]
            .compactMap { $0 }.filter { $0 > 0 }
        if let best = cands.max() { return best }
        var st = statfs()
        if statfs(path, &st) == 0, st.f_bsize > 0 {
            return Int64(st.f_bavail) * Int64(st.f_bsize)
        }
        return nil
    }
    static func freeSpace(at path: String) -> Int64 {
        availableCapacity(at: path) ?? 0
    }
    /// Legacy scattered marker location (pre-2026-12-19): beside the
    /// .app bundle / inside the data folder. Read for compatibility,
    /// migrated into the marker folder, never written anymore.
    static func legacyMarkerPath(forTarget target: String, kind: String) -> String {
        kind == "应用" ? target + ".papack.json" : target + "/.papack.json"
    }
    /// The one marker folder for this kind on this disk: app markers
    /// live in the external Applications folder, data markers in the
    /// external AppData folder — two separate .papack-markers
    /// folders, nothing scattered beside bundles or inside data.
    static func markerFolder(forProfile profile: DiskProfile, kind: String) -> String {
        (kind == "应用" ? profile.appFolder : profile.dataFolder) + "/.papack-markers"
    }
    static func markerFolder(forTarget target: String, kind: String) -> String {
        // Resolve the configured disk this target belongs to (profiles
        // persisted in UserDefaults; FS has no Model access).
        if let json = UserDefaults.standard.string(forKey: "diskProfilesJSON"),
           let data = json.data(using: .utf8),
           let profiles = try? JSONDecoder().decode([DiskProfile].self, from: data) {
            var best: (profile: DiskProfile, len: Int)? = nil
            for profile in profiles {
                for folder in [profile.appFolder, profile.dataFolder]
                where target == folder || target.hasPrefix(folder + "/") {
                    if best == nil || folder.count > best!.len {
                        best = (profile, folder.count)
                    }
                }
            }
            if let best { return markerFolder(forProfile: best.profile, kind: kind) }
        }
        // Fallback (unconfigured path): beside the target's parent.
        return (target as NSString).deletingLastPathComponent + "/.papack-markers"
    }
    private static func markerHash(_ text: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return String(format: "%016llx", hash)
    }
    static func markerPath(forTarget target: String, kind: String) -> String {
        let base = (target as NSString).lastPathComponent
            .replacingOccurrences(of: " ", with: "-")
        let prefix = kind == "应用" ? "app-" : "data-"
        let name = "\(prefix)\(base)-\(markerHash(kind + "|" + target)).json"
        return markerFolder(forTarget: target, kind: kind) + "/" + name
    }
    private static func writeMarkerObject(_ marker: PapackMarker,
                                          target: String, kind: String) -> Bool {
        let path = markerPath(forTarget: target, kind: kind)
        let folder = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: folder,
                                                 withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(marker),
              (try? data.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil
        else { return false }
        // Central copy verified in place: the scattered legacy marker
        // (if any) goes away — markers live in the marker folder only.
        let legacy = legacyMarkerPath(forTarget: target, kind: kind)
        if legacy != path, exists(legacy) {
            _ = try? FileManager.default.removeItem(atPath: legacy)
        }
        return true
    }
    @discardableResult
    static func writeMarker(target: String, kind: String, bundleID: String,
                            appName: String, sourcePath: String,
                            confidence: String, dataScope: Bool? = nil,
                            dataPairs: [String]? = nil) -> Bool {
        let folderName = kind == "应用" ? "你选择的外置应用文件夹" : "你选择的外置数据文件夹"
        let marker = PapackMarker(
            description: "Papack 迁移记号：此\(kind)由 Papack 迁移到外置硬盘，"
                + "记号文件统一放在\(folderName)的 .papack-markers 文件夹里，"
                + "不散放在应用/数据旁边。本文件记录 Bundle ID、原路径与外置路径，"
                + "用于重装应用后识别配对，并记录迁移范围（dataScope："
                + "true=应用+数据一起迁移，false=只迁移应用、数据绝不动；"
                + "一键修复严格按此范围处理）。纯文本 JSON，无可执行代码，"
                + "可安全删除（删除后仍可靠符号链接与迁移记录识别）。",
            bundleID: bundleID, appName: appName,
            sourcePath: sourcePath, kind: kind,
            date: Date().timeIntervalSince1970,
            confidence: confidence, targetPath: target,
            dataScope: dataScope, dataPairs: dataPairs)
        return writeMarkerObject(marker, target: target, kind: kind)
    }
    static func readMarker(target: String, kind: String) -> PapackMarker? {
        // Central marker folder first, legacy scattered location second
        // (old markers keep working until the sweep migrates them).
        for path in [markerPath(forTarget: target, kind: kind),
                     legacyMarkerPath(forTarget: target, kind: kind)] {
            if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
               let marker = try? JSONDecoder().decode(PapackMarker.self, from: data),
               marker.kind == kind,
               // A marker that names a different target than the one
               // being checked is forged/stale: never trust it.
               marker.targetPath == nil || marker.targetPath == target {
                return marker
            }
        }
        return nil
    }
    /// Move a legacy scattered marker into the marker folder.
    /// Returns true when a scattered marker was collected.
    @discardableResult
    static func migrateLegacyMarker(target: String, kind: String) -> Bool {
        let legacy = legacyMarkerPath(forTarget: target, kind: kind)
        guard exists(legacy) else { return false }
        if exists(markerPath(forTarget: target, kind: kind)) {
            _ = try? FileManager.default.removeItem(atPath: legacy)
            return !exists(legacy)
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: legacy)),
              var marker = try? JSONDecoder().decode(PapackMarker.self, from: data)
        else { return false }
        marker.targetPath = target
        return writeMarkerObject(marker, target: target, kind: kind) && !exists(legacy)
    }
    /// Remove the marker wherever it is (central folder + legacy).
    static func removeMarker(target: String, kind: String) {
        _ = trashItem(markerPath(forTarget: target, kind: kind))
        _ = trashItem(legacyMarkerPath(forTarget: target, kind: kind))
    }
    /// 迁回本机后外置清理干净、什么都不留：本体、记号文件直接删除
    /// （调用前已验证本机副本完整），空的记号文件夹/数据父文件夹一并清掉。
    /// 只在迁回成功后调用；删除/双份处理仍走废纸篓可恢复。
    @discardableResult
    static func removeExternalClean(target: String, kind: String) -> Bool {
        if isDangerousRemovalPath(target) { return false }
        // Configured roots (every profile's appFolder/dataFolder)
        // are never removed here, however empty they look: an
        // empty AppData/Applications root is the user's configured
        // destination, and a target equal to a root is a bad
        // record, not a cleanup candidate.
        var roots: Set<String> = []
        if let json = UserDefaults.standard.string(forKey: "diskProfilesJSON"),
           let data = json.data(using: .utf8),
           let profiles = try? JSONDecoder().decode(
               [DiskProfile].self, from: data) {
            for profile in profiles {
                roots.insert(standardized(profile.appFolder))
                roots.insert(standardized(profile.dataFolder))
            }
        }
        if roots.contains(standardized(target)) { return false }
        let marker = markerPath(forTarget: target, kind: kind)
        _ = removeItem(marker)
        _ = removeItem(legacyMarkerPath(forTarget: target, kind: kind))
        var ok = removeItem(target)
        if !ok && (exists(target) || isSymlink(target)) {
            // SMB: FileManager can delete contents yet fail on the
            // top bundle dirs, leaving an empty shell; a broken
            // symlink (exists() == false) can likewise survive
            // removeItem. rm -rf removes shell and broken link
            // alike (contents already verified copied back before
            // this is ever called).
            _ = run("/bin/rm", ["-rf", target])
            ok = !exists(target) && !isSymlink(target)
        }
        // Empty marker folder goes too (other markers keep it
        // alive), unless it is itself a configured root.
        let mf = (marker as NSString).deletingLastPathComponent
        if !roots.contains(standardized(mf)),
           let items = try? FileManager.default.contentsOfDirectory(atPath: mf),
           items.isEmpty { _ = removeItem(mf) }
        if kind == "数据" {
            // <extData>/<AppName>/ parent: remove when nothing left
            // inside, but never the configured data/app root itself
            // (target directly under the root leaves parent == root).
            let parent = (target as NSString).deletingLastPathComponent
            if !roots.contains(standardized(parent)),
               let items = try? FileManager.default.contentsOfDirectory(atPath: parent),
               items.allSatisfy({ $0 == ".DS_Store" }) {
                _ = removeItem(parent)
            }
        }
        return ok && !exists(target) && !isSymlink(target)
    }
    /// Nearest existing ancestor (folder may not be created yet).
    static func existingAncestor(_ path: String) -> String {
        var p = path
        while !p.isEmpty && p != "/" && !exists(p) {
            p = (p as NSString).deletingLastPathComponent
        }
        return p.isEmpty ? "/" : p
    }
    /// Stable volume identity: volume UUID when available, else the
    /// device number (network mounts like NAS have no UUID).
    static func volumeIdentity(_ path: String) -> String? {
        // Resolve symlinks first: a link inside one volume pointing at
        // another must report the target volume, not the link's.
        let anc = (existingAncestor(path) as NSString).resolvingSymlinksInPath
        if let v = try? URL(fileURLWithPath: anc).resourceValues(
            forKeys: [.volumeUUIDStringKey]),
           let uuid = v.volumeUUIDString, !uuid.isEmpty {
            return "uuid:" + uuid
        }
        if let n = (try? FileManager.default.attributesOfItem(atPath: anc))?[.systemNumber] as? NSNumber {
            return "dev:\(n.int64Value)"
        }
        return nil
    }
    /// true = same volume, false = different volumes, nil = cannot tell
    /// (disk not mounted). App folder + data folder must be same volume.
    static func sameVolume(_ a: String, _ b: String) -> Bool? {
        // Unmounted /Volumes/<name>: identity would resolve to the
        // internal disk (existing ancestor "/") and lie. Unknown.
        for p in [a, b] where p.hasPrefix("/Volumes/") {
            if !volumeMounted(forPath: p) { return nil }
        }
        func volPrefix(_ p: String) -> String? {
            guard p.hasPrefix("/Volumes/") else { return nil }
            let parts = p.split(separator: "/")
            return parts.count >= 2 ? "/Volumes/\(parts[1])" : nil
        }
        if let pa = volPrefix(a), let pb = volPrefix(b) {
            let ra = (pa as NSString).resolvingSymlinksInPath
            let rb = (pb as NSString).resolvingSymlinksInPath
            if ra == rb { return true }
            // Different /Volumes names could still be one volume via a
            // symlink/alias; fall through to UUID identity comparison.
        }
        guard let ia = volumeIdentity(a), let ib = volumeIdentity(b) else { return nil }
        return ia == ib
    }
    /// Normalize a configured folder: trim, drop trailing slashes.
    static func normalizedFolder(_ path: String) -> String {
        var p = path.trimmingCharacters(in: .whitespaces)
        while p.count > 1 && p.hasSuffix("/") { p = String(p.dropLast()) }
        return p
    }
    /// Mount point of the volume holding `path`: /Volumes/<name> when
    /// applicable, else walk up until the device number changes.
    static func mountPoint(of path: String) -> String {
        if path.hasPrefix("/Volumes/") {
            let parts = path.split(separator: "/")
            if parts.count >= 2 { return "/Volumes/\(parts[1])" }
        }
        func device(_ p: String) -> NSNumber? {
            (try? FileManager.default.attributesOfItem(atPath: p))?[.systemNumber] as? NSNumber
        }
        var cur = existingAncestor(path)
        // Unknown device: walking up would compare nil == nil all
        // the way to "/" and claim the root volume. Stop here.
        guard let dev = device(cur) else { return cur }
        while cur != "/" {
            let parent = (cur as NSString).deletingLastPathComponent
            if parent.isEmpty || device(parent) != dev { break }
            cur = parent
        }
        return cur
    }
    /// includeRows=false is the lightweight capacity-only read (no
    /// diskutil/smartctl subprocess) safe for the sidebar cache.
    static func volumeInfo(forPath path: String, includeRows: Bool = true) -> VolumeInfo? {
        // Unmounted /Volumes/<name> must not report the internal disk.
        if path.hasPrefix("/Volumes/"), !volumeMounted(forPath: path) { return nil }
        let anc = (existingAncestor(path) as NSString).resolvingSymlinksInPath
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeURLKey,
            .volumeLocalizedFormatDescriptionKey, .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey, .volumeIsReadOnlyKey,
            .volumeIsInternalKey, .volumeIsLocalKey, .volumeIsEjectableKey,
            .volumeUUIDStringKey]
        guard let v = try? URL(fileURLWithPath: anc).resourceValues(forKeys: keys)
        else { return nil }
        var info = VolumeInfo()
        info.name = v.volumeName ?? (anc as NSString).lastPathComponent
        info.mountPoint = mountPoint(of: anc)
        info.format = v.volumeLocalizedFormatDescription ?? ""
        info.total = Int64(v.volumeTotalCapacity ?? 0)
        info.available = availableCapacity(at: anc)
        info.writable = !(v.volumeIsReadOnly ?? false)
        info.isInternal = v.volumeIsInternal ?? false
        info.isLocal = v.volumeIsLocal ?? true
        info.isEjectable = v.volumeIsEjectable ?? false
        info.connection = connectionLabel(forPath: anc)
        info.uuid = v.volumeUUIDString ?? ""
        info.rows = includeRows
            ? diskutilRows(mountPoint: info.mountPoint, isLocal: info.isLocal) : []
        return info
    }
    /// Extra hardware facts from diskutil (protocol, media type, SMART…).
    /// Network volumes (NAS) have no SMART: say so honestly.
    static func diskutilRows(mountPoint: String, isLocal: Bool) -> [(String, String)] {
        guard isLocal, mountPoint.hasPrefix("/Volumes/") || mountPoint == "/"
        else { return [("SMART 健康度", "网络卷（NAS），读不到 SMART")] }
        let (code, out) = run("/usr/sbin/diskutil", ["info", mountPoint])
        guard code == 0 else {
            return [("SMART 健康度", "读不到（diskutil 无此卷信息）")]
        }
        let wanted: [(String, String)] = [
            ("Device Identifier", "设备"), ("Protocol", "接口"),
            ("Media Type", "介质"), ("Solid State", "固态硬盘"),
            ("Device Location", "位置"), ("Removable Media", "可移动介质"),
            ("Owners", "所有权"), ("SMART Status", "SMART 健康度"),
        ]
        var rows: [(String, String)] = []
        for (key, label) in wanted {
            for line in out.split(separator: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                guard t.hasPrefix(key + ":") else { continue }
                var val = String(t.dropFirst(key.count + 1))
                    .trimmingCharacters(in: .whitespaces)
                if key == "SMART Status" {
                    switch val {
                    case "Verified": val = "健康（Verified）"
                    case "Failing": val = "⚠ 故障警告（Failing），尽快备份换盘"
                    case "Not Supported": val = FS.smartViaSmartctl(out: out)
                    default: break
                    }
                }
                if val == "Yes" { val = "是" } else if val == "No" { val = "否" }
                if val == "External" { val = "外置" } else if val == "Internal" { val = "内置" }
                if val == "Fixed" { val = "固定" } else if val == "Removable" { val = "可移动" }
                if val == "Enabled" { val = "已启用" } else if val == "Disabled" { val = "未启用" }
                rows.append((label, val))
                break
            }
        }
        if !rows.contains(where: { $0.0 == "SMART 健康度" }) {
            rows.append(("SMART 健康度", "读不到"))
        }
        return rows
    }

    /// macOS natively refuses SMART over USB (only internal + Thunderbolt
    /// are exposed). If smartctl is installed, try it anyway (some bridges
    /// or future macOS may allow it); otherwise explain honestly.
    static func smartViaSmartctl(out: String) -> String {
        var dev = ""
        for line in out.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("Device Identifier:") {
                dev = String(t.dropFirst("Device Identifier:".count))
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        let candidates = ["/opt/homebrew/bin/smartctl", "/usr/local/bin/smartctl"]
        if let ctl = candidates.first(where: { FS.exists($0) }), !dev.isEmpty {
            for args in [["-a", "/dev/\(dev)"],
                         ["-d", "sntjmicron", "-a", "/dev/\(dev)"],
                         ["-d", "sat", "-a", "/dev/\(dev)"]] {
                let (_, o) = run(ctl, args)
                if o.contains("PASSED") || o.contains("Percentage Used")
                    || o.contains("SMART overall-health") {
                    var parts: [String] = []
                    if o.contains("PASSED") { parts.append("健康（PASSED）") }
                    for line in o.split(separator: "\n") {
                        let t = line.trimmingCharacters(in: .whitespaces)
                        if t.hasPrefix("Percentage Used:") {
                            parts.append("寿命已用 " + String(t.dropFirst("Percentage Used:".count))
                                .trimmingCharacters(in: .whitespaces))
                        }
                        if t.hasPrefix("Temperature:") {
                            parts.append("温度 " + String(t.dropFirst("Temperature:".count))
                                .trimmingCharacters(in: .whitespaces))
                        }
                    }
                    if !parts.isEmpty {
                        return parts.joined(separator: " · ") + "（smartctl 读取）"
                    }
                }
            }
            return "读不到：macOS 系统限制，USB 盘不开放 SMART（不是硬盘故障）。桥接芯片本身支持透传，但被 macOS 挡住；想读只能装 SAT 驱动并降低启动安全（不建议），或换雷电硬盘盒，或插到 Windows/Linux 上读。"
        }
        return "读不到：macOS 系统限制，USB 盘不开放 SMART（不是硬盘故障）。装 smartmontools 也绕不过系统限制；想读只能装 SAT 驱动并降低启动安全（不建议），或换雷电硬盘盒，或插到 Windows/Linux 上读。"
    }
    static func fmtSize(_ bytes: Int64) -> String {
        if bytes == -2 { return "超时跳过" }
        if bytes < 0 { return "计算中…" }
        if bytes == 0 { return "0 字节" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}


