//
//  Scanner.swift
//  Diskly
//
//  Core scanner primitives — shareable between the app and the benchmark.
//  No AppKit, no FileNode, no UI dependencies. The app fills in the
//  tree-builder in Model.swift via `extension Scanner`; the benchmark
//  compiles this file alongside bench.swift and supplies its own simpler
//  Node type to drive the same `entries(of:)` and `DirRegistry`.
//

import Foundation
import Darwin
import os
import Synchronization

/// Caps how many directory subtrees scan concurrently. Unbounded fan-out
/// (one task per directory) regresses on trees with many tiny dirs — e.g.
/// node_modules — where scheduler overhead swamps the work; bounded to
/// ~core count it's ~2× faster on deep trees with no regression on wide ones.
nonisolated final class ScanGate: @unchecked Sendable {
    private let active = Mutex(0)
    private let limit: Int
    init(limit: Int) { self.limit = limit }
    func tryAcquire() -> Bool {
        active.withLock { a in
            if a < limit { a += 1; return true }
            return false
        }
    }
    func release() { active.withLock { $0 -= 1 } }
}

/// (device, inode) key for a filesystem directory. Firmlinks and bind mounts
/// expose the same physical directory via multiple paths; this lets the scanner
/// recognize "already walked" regardless of which path led there.
nonisolated private struct InodeKey: Hashable, Sendable {
    let dev: dev_t; let ino: ino_t
}

/// Identity of a file's data: the APFS clone id (common to clones and
/// hardlinks), or the file id of a hardlink on volumes without clone ids.
nonisolated struct ShareKey: Hashable, Sendable {
    let dev: dev_t; let id: UInt64
}

/// Per-scan bookkeeping: directories already walked, shared data already
/// charged, and directories that could not be read.
///
/// Guards against walking the same physical directory twice. macOS Catalina+
/// splits the boot disk into a read-only System volume ("/") and a writable
/// Data volume ("/System/Volumes/Data") connected by firmlinks: every path
/// "/System/Volumes/Data/<X>" is also reachable as "/<X>" — same device, same
/// inode. Without this guard, scanning "/" walks the Data volume twice and the
/// reported total exceeds the disk size. The firmlink source (e.g. "/Users")
/// is the canonical, user-facing path, so we always skip its Data-volume
/// counterpart; the (dev, ino) set also catches bind mounts and "/Volumes"
/// re-entry loops.
nonisolated final class DirRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: Set<InodeKey> = []
    /// Subpaths of the Data volume that have a firmlink source at "/" — these
    /// are walked via their firmlink path, never via the Data mount path.
    private let firmlinkTargets: Set<String>
    private let skipMountedVolumes: Bool
    private let rootPath: String
    private var claimed: [ShareKey: Int64] = [:]  // bytes charged so far
    private var mounts: [dev_t: Bool] = [:]      // device → walk it?
    private var failures: [String: Int32] = [:]

    /// `claimed`: shared data already charged elsewhere (per-folder rescan).
    init(rootPath: String, claimed: [ShareKey: Int64] = [:]) {
        self.rootPath = rootPath
        self.claimed = claimed
        self.firmlinkTargets = Self.loadFirmlinkTargets()
        self.skipMountedVolumes = rootPath == "/"
    }

    /// Path → errno of every directory that could not be read.
    var unreadable: [String: Int32] { lock.withLock { failures } }

    func failed(_ path: String, _ error: Int32) {
        // Deleted or replaced while scanning: nothing was missed. EDEADLK is a
        // cloud-only folder we refuse to download (see scanSetup): no local data.
        if error == ENOENT || error == ENOTDIR || error == EDEADLK { return }
        lock.withLock { failures[path] = error }
    }

    /// Cut entries (of the directory open at `fd`) down to what this scan
    /// hasn't charged yet, so clones and hardlinks count once.
    ///
    /// Equal ids with different sizes need a second look. A clone that gained a
    /// resource fork keeps its id: that id is charged up to its largest member,
    /// whatever the walk order. But some system files (MobileAsset) carry ids
    /// that collide between unrelated files; those don't have the may-share
    /// flag and are charged in full.
    func charge(_ entries: inout [Scanner.DirEntry], in fd: Int32) {
        lock.lock(); defer { lock.unlock() }
        for i in entries.indices {
            guard let key = entries[i].shared else { continue }
            let size = entries[i].size
            // One hash for the common cases (new id, or same size again).
            guard let before = claimed.updateValue(size, forKey: key) else { continue }
            if size < before { claimed[key] = before }
            // Rare (137 files on a 10M-file disk), so worth a syscall here.
            if size != before, !Self.mayShareBlocks(fd, entries[i].name) {
                claimed[key] = before
                continue
            }
            if size > before {
                entries[i].size = size - before
            } else {
                entries[i].size = 0
                entries[i].shared = nil
            }
        }
    }

    /// Not requested in the bulk read: it made clone-heavy scans ~40% slower.
    private static func mayShareBlocks(_ fd: Int32, _ name: String) -> Bool {
        var al = attrlist()
        al.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        al.forkattr = attrgroup_t(UInt32(ATTR_CMNEXT_EXT_FLAGS))
        var buf = (length: UInt32(0), low: UInt32(0), high: UInt32(0))
        let options = UInt32(FSOPT_ATTR_CMN_EXTENDED) | UInt32(FSOPT_NOFOLLOW)
        guard getattrlistat(fd, name, &al, &buf, MemoryLayout.size(ofValue: buf),
                            UInt(options)) == 0 else { return true }
        return buf.low & UInt32(EF_MAY_SHARE_BLOCKS) != 0
    }

    /// True if the directory open at `fd` (full path `path`) should be
    /// recursed into. Returns false for:
    /// - the Data-volume side of a firmlink (the "/" side handles it), and
    /// - any directory whose (device, inode) was already walked.
    /// Identity comes from fstat(2) on the open fd — no path re-resolution.
    func shouldWalk(path: String, fd: Int32) -> Bool {
        if skipMountedVolumes, path == "/Volumes" { return false }
        // Nix's dedup index contains hard links to files already represented
        // by normal store paths. Walking it is slow and double-counts storage.
        if path == "/nix/store/.links", path != rootPath { return false }
        // Grafted views of disk images stored in Preboot, already counted there.
        if path == "/System/Volumes/Preboot/Cryptexes", path != rootPath { return false }
        let dataMount = "/System/Volumes/Data/"
        if path.hasPrefix(dataMount) {
            let rest = String(path.dropFirst(dataMount.count))
            // Exact match on the firmlink target (right column of
            // /usr/share/firmlinks) — handles nested targets like
            // "System/Library/Caches", not just top-level ones.
            if firmlinkTargets.contains(rest) { return false }
        }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return true } // unreadable → just walk it
        let key = InodeKey(dev: st.st_dev, ino: st.st_ino)
        lock.lock(); defer { lock.unlock() }
        if path != rootPath {
            let walk = mounts[st.st_dev] ?? isOnScannedDisk(fd)
            mounts[st.st_dev] = walk
            if !walk { return false }
        }
        return seen.insert(key).inserted
    }

    /// False for filesystems whose bytes are not on the scanned disk: network
    /// mounts (e.g. OrbStack's NFS view of its own disk image) and, for a "/"
    /// scan, anything outside the boot APFS container (mounted disk images,
    /// simulator runtimes — their image files are already counted).
    private func isOnScannedDisk(_ fd: Int32) -> Bool {
        var fs = statfs(), root = statfs()
        guard fstatfs(fd, &fs) == 0, statfs(rootPath, &root) == 0 else { return true }
        if fs.f_fsid.val.0 == root.f_fsid.val.0 { return true }
        if fs.f_flags & UInt32(MNT_LOCAL) == 0 { return root.f_flags & UInt32(MNT_LOCAL) == 0 }
        return !skipMountedVolumes || Self.container(fs) == Self.container(root)
    }

    /// "/dev/disk3s1s1" → "/dev/disk3".
    private static func container(_ fs: statfs) -> String {
        var fs = fs
        let dev = withUnsafeBytes(of: &fs.f_mntfromname) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return dev.replacingOccurrences(of: "(disk[0-9]+)s.*", with: "$1",
                                        options: .regularExpression)
    }

    /// Targets (right column) of "/usr/share/firmlinks", loaded once per scan.
    static func loadFirmlinkTargets() -> Set<String> {
        guard let text = try? String(contentsOfFile: "/usr/share/firmlinks",
                                      encoding: .utf8) else { return [] }
        var out = Set<String>()
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t")
            guard parts.count == 2 else { continue }
            out.insert(String(parts[1]))
        }
        return out
    }
}

// MARK: - Scanner primitives

nonisolated enum Scanner {
    private static let log = Logger(subsystem: "com.diskly.app", category: "scan")

    static func reportSlow(_ action: String, path: String, since start: Date,
                           threshold: TimeInterval = 1) {
        let seconds = Date().timeIntervalSince(start)
        if seconds >= threshold {
            log.notice("Slow scan \(action, privacy: .public): \(seconds, format: .fixed(precision: 2))s \(path, privacy: .public)")
        }
    }

    /// One-time process setup for scanning, triggered on first directory open:
    /// - Never materialize dataless (iCloud / file-provider) files: open() on
    ///   a dataless directory otherwise blocks on a network recall — a disk
    ///   scanner must measure, not download. Constants from sys/resource.h
    ///   (not exposed to Swift by name).
    /// - Raise RLIMIT_NOFILE: the openat-based walk holds one fd per
    ///   in-progress directory (≈ parallel chains × tree depth), which can
    ///   exceed the default 256 soft limit.
    static let scanSetup: Void = {
        _ = setiopolicy_np(3 /* IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES */,
                           0 /* IOPOL_SCOPE_PROCESS */,
                           1 /* IOPOL_MATERIALIZE_DATALESS_FILES_OFF */)
        var rl = rlimit()
        if getrlimit(RLIMIT_NOFILE, &rl) == 0 {
            rl.rlim_cur = min(10240, rl.rlim_max)   // rlim_max may be "infinity" (huge) — min handles it
            _ = setrlimit(RLIMIT_NOFILE, &rl)
        }
    }()

    /// Open a directory for scanning. Returns -1 on error.
    static func openDir(_ path: String, registry: DirRegistry? = nil) -> Int32 {
        openDir(at: AT_FDCWD, path, path: path, registry: registry)
    }

    /// Open a subdirectory relative to an already-open parent directory.
    /// openat(2) resolves only the single final component — the parent chain
    /// was resolved once when the parent was opened. Profiling showed the
    /// scan bottlenecked in full-path open(), which re-resolves every path
    /// component for every directory.
    static func openDir(at parent: Int32, _ name: String, path: String,
                        registry: DirRegistry? = nil) -> Int32 {
        _ = scanSetup
        let start = Date()
        var fd: Int32
        repeat { fd = openat(parent, name, O_RDONLY | O_DIRECTORY) } while fd < 0 && errno == EINTR
        if fd < 0 { registry?.failed(path, errno) }
        reportSlow("open", path: path, since: start)
        return fd
    }

    /// One directory entry: name, type, and allocated size — everything the scan
    /// needs, all from a single bulk syscall (no per-file stat). `shared`
    /// identifies data that other files may hold too (hardlink or APFS clone).
    struct DirEntry {
        let name: String; let isDir: Bool; let isLink: Bool; var size: Int64
        var shared: ShareKey? = nil
    }

    /// Read a directory in one `getattrlistbulk(2)` syscall per batch — name,
    /// object type, and allocated size for many entries at once, with no
    /// per-`URL` object or per-file `resourceValues` bridging. ~2–4× faster
    /// than `contentsOfDirectory` + `resourceValues` on large trees (measured).
    /// Symlinks report size 0 (their own storage is negligible; we don't follow
    /// them).
    ///
    /// Sharing: APFS clones report full ALLOCSIZE each but carry the same
    /// CLONEID while their file data is identical; writing to one gives it a new
    /// id. So each id is charged once through `registry` (see `charge`),
    /// which also covers hardlinks. CLONE_REFCNT would narrow this to actual
    /// clones but made clone-heavy scans ~40% slower (CLONEID alone is cheap).
    /// Limit: a clone modified after copying is charged in full, including
    /// blocks it still shares (no cheap per-extent API exists). Members of one
    /// id that each add their own extras are charged only the largest, and
    /// unrelated files colliding on id *and* size count once.
    /// Core bulk read from an already-open directory fd. Does NOT close `fd`.
    static func entries(fd: Int32, path: String, registry: DirRegistry) -> [DirEntry] {
        let start = Date()
        defer { reportSlow("enumerate", path: path, since: start) }
        var al = attrlist()
        al.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        al.commonattr = attrgroup_t(UInt32(ATTR_CMN_RETURNED_ATTRS) | UInt32(ATTR_CMN_ERROR)
                                    | UInt32(ATTR_CMN_NAME) | UInt32(ATTR_CMN_OBJTYPE)
                                    | UInt32(ATTR_CMN_DEVID) | UInt32(ATTR_CMN_FILEID))
        al.fileattr = attrgroup_t(UInt32(ATTR_FILE_LINKCOUNT) | UInt32(ATTR_FILE_ALLOCSIZE))
        // FSOPT_ATTR_CMN_EXTENDED reinterprets forkattr as ATTR_CMNEXT_*.
        al.forkattr = attrgroup_t(UInt32(ATTR_CMNEXT_CLONEID))

        let bufSize = 256 * 1024
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 8)
        defer { buf.deallocate() }

        var out: [DirEntry] = []
        while true {
            let n = getattrlistbulk(fd, &al, buf, bufSize, UInt64(FSOPT_ATTR_CMN_EXTENDED))
            if n < 0 && errno == EINTR { continue }
            if n < 0 { registry.failed(path, errno) }
            if n <= 0 { break }                       // 0 = done, <0 = error
            var entry = buf
            for _ in 0..<n {
                // Each entry: u_int32 length, then attrs packed in bitmap order.
                let length = entry.loadUnaligned(as: UInt32.self)
                var f = entry + MemoryLayout<UInt32>.size
                let returned = f.loadUnaligned(as: attribute_set_t.self)
                f += MemoryLayout<attribute_set_t>.size

                var err: UInt32 = 0
                if returned.commonattr & attrgroup_t(UInt32(ATTR_CMN_ERROR)) != 0 {
                    err = f.loadUnaligned(as: UInt32.self); f += MemoryLayout<UInt32>.size
                }
                var name = ""
                if returned.commonattr & attrgroup_t(UInt32(ATTR_CMN_NAME)) != 0 {
                    let ref = f.loadUnaligned(as: attrreference_t.self)
                    name = String(cString: (f + Int(ref.attr_dataoffset))
                        .assumingMemoryBound(to: CChar.self))
                    f += MemoryLayout<attrreference_t>.size
                }
                var dev: dev_t = 0
                if returned.commonattr & attrgroup_t(UInt32(ATTR_CMN_DEVID)) != 0 {
                    dev = f.loadUnaligned(as: dev_t.self); f += MemoryLayout<dev_t>.size
                }
                var objType: UInt32 = 0
                if returned.commonattr & attrgroup_t(UInt32(ATTR_CMN_OBJTYPE)) != 0 {
                    objType = f.loadUnaligned(as: UInt32.self)
                    f += MemoryLayout<fsobj_type_t>.size
                }
                var fileID: UInt64 = 0
                if returned.commonattr & attrgroup_t(UInt32(ATTR_CMN_FILEID)) != 0 {
                    fileID = f.loadUnaligned(as: UInt64.self); f += MemoryLayout<UInt64>.size
                }
                var links: UInt32 = 1    // file attrs are absent for dirs, symlinks
                if returned.fileattr & attrgroup_t(UInt32(ATTR_FILE_LINKCOUNT)) != 0 {
                    links = f.loadUnaligned(as: UInt32.self); f += MemoryLayout<UInt32>.size
                }
                var size: Int64 = 0
                if returned.fileattr & attrgroup_t(UInt32(ATTR_FILE_ALLOCSIZE)) != 0 {
                    size = f.loadUnaligned(as: off_t.self); f += MemoryLayout<off_t>.size
                }
                var cloneID: UInt64 = 0  // APFS only
                if returned.forkattr & attrgroup_t(UInt32(ATTR_CMNEXT_CLONEID)) != 0 {
                    cloneID = f.loadUnaligned(as: UInt64.self)
                }
                // Clone and file ids share a number space, so one set serves both.
                var shared: ShareKey?
                if size > 0, cloneID != 0 || links > 1 {
                    shared = ShareKey(dev: dev, id: cloneID != 0 ? cloneID : fileID)
                }
                // VDIR=2, VLNK=5 (BSD vnode.h object types — stable ABI).
                if err == 0, !name.isEmpty, name != ".", name != ".." {
                    out.append(DirEntry(name: name, isDir: objType == 2,
                                        isLink: objType == 5, size: size, shared: shared))
                }
                entry += Int(length)
            }
        }
        registry.charge(&out, in: fd)
        return out
    }
}
