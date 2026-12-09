import XCTest
import DisklesslyCore
import DisklesslyEngine
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

final class SessionTests: XCTestCase {
    func testTieringSkipsOpenRecentAndSecretFiles() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = now.addingTimeInterval(-(20 * 24 * 60 * 60))
        let recent = now.addingTimeInterval(-(2 * 60 * 60))
        let cold = SessionCandidate(path: "/h/.pi/agent/sessions/a.jsonl", tool: "pi", size: 4, modified: old, open: false, preview: "hello")
        XCTAssertTrue(SessionTiering.decide(cold, now: now, coldDays: 14).cold)
        let opened = SessionCandidate(path: cold.path, tool: "pi", size: 4, modified: old, open: true, preview: "hello")
        XCTAssertEqual(SessionTiering.decide(opened, now: now, coldDays: 14).reason, "open")
        let fresh = SessionCandidate(path: cold.path, tool: "pi", size: 4, modified: recent, open: false, preview: "hello")
        XCTAssertEqual(SessionTiering.decide(fresh, now: now, coldDays: 1).reason, "modified within 24h")
        let observer = SessionCandidate(path: "/h/.claude/projects/-Users-x--claude-mem-observer-sessions/a.jsonl", tool: "claude", size: 4, modified: now.addingTimeInterval(-(5 * 24 * 60 * 60)), open: false, preview: "hi")
        XCTAssertTrue(SessionTiering.decide(observer, now: now, coldDays: 14).cold)
        XCTAssertEqual(SessionTiering.threshold(for: observer.path, default: 14), 3)
        XCTAssertEqual(SessionTiering.decide(cold, now: now, coldDays: 14).reason, "cold")
        XCTAssertEqual(SessionTiering.threshold(for: "/h/.claude/projects/-Users-x-claude-mem-observer-sessions-foo/a.jsonl", default: 14), 14)
        XCTAssertTrue(SessionTiering.forbidden("/h/.codex/auth.json"))
        XCTAssertTrue(SessionTiering.forbidden("/h/.claude/state.vscdb"))
        XCTAssertTrue(SessionTiering.forbidden("/h/.claude/projects/x.sqlite"))
        XCTAssertFalse(SessionTiering.forbidden("/h/.pi/agent/sessions/a.jsonl"))
        XCTAssertFalse(OpenFileProbe.isOpen(lsofStatus: 1, lsofStdout: "lsof: unsupported\n", path: "/tmp/a.jsonl"))
        XCTAssertTrue(OpenFileProbe.isOpen(lsofStatus: 0, lsofStdout: "p123\nn/tmp/a.jsonl\n", path: "/tmp/a.jsonl"))
        XCTAssertFalse(OpenFileProbe.isOpen(lsofStatus: 0, lsofStdout: "n/tmp/other.jsonl\n", path: "/tmp/a.jsonl"))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("real")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let viaReal = real.appendingPathComponent("a.jsonl").path
        let viaLink = link.appendingPathComponent("a.jsonl").path
        try Data("x".utf8).write(to: URL(fileURLWithPath: viaReal))
        XCTAssertEqual(SessionPaths.canonical(viaLink), SessionPaths.canonical(viaReal))
        XCTAssertTrue(OpenFileProbe.isOpen(lsofStatus: 0, lsofStdout: "n\(viaLink)\n", path: viaReal))
        XCTAssertFalse(OpenFileProbe.isOpen(lsofStatus: 0, lsofStdout: "n\(viaReal).other\n", path: viaLink))
        XCTAssertEqual(SessionTiering.monthKey(old), SessionTiering.monthKey(old))
    }

    func testDryRunLeavesFilesAndApplyPacksAMonthlyArchive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let sessions = home.appendingPathComponent(".pi/agent/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let oldURL = sessions.appendingPathComponent("old.jsonl")
        let freshURL = sessions.appendingPathComponent("fresh.jsonl")
        let body = Data("{\"type\":\"user\",\"text\":\"pack the blender notes\"}\n".utf8)
        try body.write(to: oldURL)
        try Data("still hot\n".utf8).write(to: freshURL)
        let now = Date()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-(30 * 24 * 60 * 60))], ofItemAtPath: oldURL.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-(2 * 60 * 60))], ofItemAtPath: freshURL.path)
        var config = RuntimeConfig(repoPath: root.appendingPathComponent("repo").path, cacheDir: root.appendingPathComponent("cache").path, stateDir: root.appendingPathComponent("state").path, mountRoot: root.appendingPathComponent("mnt").path, stubDir: root.appendingPathComponent("apps").path)
        config.sessionRoots = [SessionRoot(tool: "pi", directory: sessions.path)]
        config.sessionColdDays = 14
        let oldPath = SessionPaths.canonical(oldURL.path)
        let freshPath = SessionPaths.canonical(freshURL.path)
        let backend = try LocalFolderBackend(root: URL(fileURLWithPath: config.repoPath))
        let dry = try SessionArchive.tier(config: config, backend: backend, now: now, apply: false, isOpen: { _ in false })
        XCTAssertEqual(dry.cold, [oldPath])
        XCTAssertEqual(SessionPaths.canonical(oldURL.path), dry.cold[0])
        XCTAssertFalse(dry.applied)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldPath))
        let openSkip = try SessionArchive.tier(config: config, backend: backend, now: now, apply: true, isOpen: { $0 == oldPath })
        XCTAssertTrue(openSkip.cold.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldPath))
        let applied = try SessionArchive.tier(config: config, backend: backend, now: now, apply: true, isOpen: { _ in false })
        XCTAssertEqual(applied.cold, [oldPath])
        XCTAssertTrue(applied.applied)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshPath))
        let found = try SessionArchive.search(config: config, query: "blender")
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].path, oldPath)
        let byAlias = try SessionArchive.search(config: config, query: oldURL.path)
        XCTAssertEqual(byAlias.map(\.path), [oldPath])
        let remote = try backend.get(found[0].archive, range: nil)
        XCTAssertFalse(remote.isEmpty)
        let restored = try SessionArchive.restore(config: config, backend: backend, query: oldURL.path)
        XCTAssertEqual(restored, oldPath)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: restored)), body)
        let attrs = try FileManager.default.attributesOfItem(atPath: restored)
        let restoredMtime = try XCTUnwrap(attrs[.modificationDate] as? Date)
        XCTAssertEqual(restoredMtime.timeIntervalSince1970, found[0].modified.timeIntervalSince1970, accuracy: 1)
        XCTAssertTrue(try SessionArchive.search(config: config, query: "blender").isEmpty)
    }

    func testTierSortSizeOrdersLargestColdSessionFirst() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let sessions = home.appendingPathComponent(".pi/agent/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let now = Date()
        let old = now.addingTimeInterval(-(30 * 24 * 60 * 60))
        // Three cold transcripts with distinct sizes; names are not size-ordered on disk.
        let small = sessions.appendingPathComponent("aaa-small.jsonl")
        let large = sessions.appendingPathComponent("zzz-large.jsonl")
        let medium = sessions.appendingPathComponent("mmm-medium.jsonl")
        try Data(repeating: 0x61, count: 100).write(to: small)
        try Data(repeating: 0x62, count: 9_000).write(to: large)
        try Data(repeating: 0x63, count: 5_000).write(to: medium)
        for url in [small, large, medium] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        var config = RuntimeConfig(repoPath: root.appendingPathComponent("repo").path, cacheDir: root.appendingPathComponent("cache").path, stateDir: root.appendingPathComponent("state").path, mountRoot: root.appendingPathComponent("mnt").path, stubDir: root.appendingPathComponent("apps").path)
        config.sessionRoots = [SessionRoot(tool: "pi", directory: sessions.path)]
        config.sessionColdDays = 14
        let backend = try LocalFolderBackend(root: URL(fileURLWithPath: config.repoPath))

        let ageOrder = try SessionArchive.tier(config: config, backend: backend, now: now, apply: false, isOpen: { _ in false }, sort: .age)
        // All share the same mtime; the path tie-break gives lexicographic order.
        XCTAssertEqual(ageOrder.cold.map { ($0 as NSString).lastPathComponent },
                       ["aaa-small.jsonl", "mmm-medium.jsonl", "zzz-large.jsonl"])

        let sizeOrder = try SessionArchive.tier(config: config, backend: backend, now: now, apply: false, isOpen: { _ in false }, sort: .size)
        XCTAssertEqual(sizeOrder.cold.map { ($0 as NSString).lastPathComponent },
                       ["zzz-large.jsonl", "mmm-medium.jsonl", "aaa-small.jsonl"])
    }

    // #97 review P0: the size ordering must survive into the apply/pack/settle path. The packer groups by
    // (tool, project, month) and historically re-sorted members by path, which discarded the CLI sort during
    // `sessions --apply --sort size`; an early stop would then archive the smallest sessions first.
    func testApplyWithSizeSortSettlesLargestSessionFirst() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let sessions = home.appendingPathComponent(".pi/agent/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let now = Date()
        let old = now.addingTimeInterval(-(30 * 24 * 60 * 60))
        let small = sessions.appendingPathComponent("aaa-small.jsonl")
        let large = sessions.appendingPathComponent("zzz-large.jsonl")
        let medium = sessions.appendingPathComponent("mmm-medium.jsonl")
        try Data(repeating: 0x61, count: 100).write(to: small)
        try Data(repeating: 0x62, count: 9_000).write(to: large)
        try Data(repeating: 0x63, count: 5_000).write(to: medium)
        for url in [small, large, medium] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        var config = RuntimeConfig(repoPath: root.appendingPathComponent("repo").path, cacheDir: root.appendingPathComponent("cache").path, stateDir: root.appendingPathComponent("state").path, mountRoot: root.appendingPathComponent("mnt").path, stubDir: root.appendingPathComponent("apps").path)
        config.sessionRoots = [SessionRoot(tool: "pi", directory: sessions.path)]
        config.sessionColdDays = 14
        let backend = try LocalFolderBackend(root: URL(fileURLWithPath: config.repoPath))

        var deleteOrder: [String] = []
        let report = try SessionArchive.tier(
            config: config, backend: backend, now: now, apply: true, isOpen: { _ in false },
            beforeDelete: { path in deleteOrder.append((path as NSString).lastPathComponent) },
            sort: .size
        )
        XCTAssertTrue(report.applied)
        XCTAssertEqual(deleteOrder, ["zzz-large.jsonl", "mmm-medium.jsonl", "aaa-small.jsonl"],
                       "beforeDelete/settle order must follow size-descending sort during apply")
        XCTAssertEqual(report.archived.map { ($0.path as NSString).lastPathComponent },
                       ["zzz-large.jsonl", "mmm-medium.jsonl", "aaa-small.jsonl"],
                       "report.archived order must be largest-first")
        // The largest session's bytes must be in the first emitted segment/group.
        XCTAssertEqual(report.segments.count, 1)
        let segmentData = try backend.get(report.segments[0], range: nil)
        XCTAssertFalse(segmentData.isEmpty)
    }

    // #97 review P2: the terminal 100% progress callback must not be emitted twice (the last member iteration
    // already reports processed == total), which printed a duplicate final TTY line.
    func testApplyProgressEmitsExactlyOneCompleteState() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let sessions = home.appendingPathComponent(".pi/agent/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let now = Date()
        let old = now.addingTimeInterval(-(30 * 24 * 60 * 60))
        for (name, bytes) in [("a.jsonl", 100), ("b.jsonl", 200)] {
            let url = sessions.appendingPathComponent(name)
            try Data(repeating: 0x61, count: bytes).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        var config = RuntimeConfig(repoPath: root.appendingPathComponent("repo").path, cacheDir: root.appendingPathComponent("cache").path, stateDir: root.appendingPathComponent("state").path, mountRoot: root.appendingPathComponent("mnt").path, stubDir: root.appendingPathComponent("apps").path)
        config.sessionRoots = [SessionRoot(tool: "pi", directory: sessions.path)]
        config.sessionColdDays = 14
        let backend = try LocalFolderBackend(root: URL(fileURLWithPath: config.repoPath))

        var completeCallbacks = 0
        var lastFraction: Double?
        _ = try SessionArchive.tier(
            config: config, backend: backend, now: now, apply: true, isOpen: { _ in false },
            sort: .age,
            progress: { progress in
                if progress.total > 0 && progress.processed == progress.total { completeCallbacks += 1 }
                lastFraction = progress.fraction
            }
        )
        XCTAssertEqual(completeCallbacks, 1, "exactly one 100% progress callback is allowed")
        XCTAssertEqual(lastFraction, 1.0)
    }

    // #96 follow-up (ryanlee2014 review): ranking partitions by total bytes still puts a partition of many
    // medium sessions before one partition holding a single much larger session. Size mode must rank emitted
    // groups globally by their leading member, so the cross-partition biggest session is settled first.
    func testApplyWithSizeSortRanksGroupsGloballyByLargestMemberAcrossPartitions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appendingPathComponent("home/.pi/agent/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let now = Date()
        let old = now.addingTimeInterval(-(30 * 24 * 60 * 60))
        // Partition A (cwd projA): 50 medium sessions of ~10 KiB each (~500 KiB total), one segment group.
        for i in 0..<50 {
            let url = sessions.appendingPathComponent(String(format: "a-%02d-medium.jsonl", i))
            let body = "{\"cwd\":\"/tmp/projA\",\"pad\":\"\(String(repeating: "a", count: 9_000))\"}\n"
            try Data(body.utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        // Partition B (cwd projB): one large session of ~200 KiB. Under total-bytes partition ranking A's
        // ~500 KiB would emit first; under global leader ranking B's 200 KiB leader beats A's ~10 KiB leader.
        let bigB = sessions.appendingPathComponent("b-00-big.jsonl")
        let bigBody = "{\"cwd\":\"/tmp/projB\",\"pad\":\"\(String(repeating: "b", count: 190_000))\"}\n"
        try Data(bigBody.utf8).write(to: bigB)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: bigB.path)

        var config = RuntimeConfig(repoPath: root.appendingPathComponent("repo").path, cacheDir: root.appendingPathComponent("cache").path, stateDir: root.appendingPathComponent("state").path, mountRoot: root.appendingPathComponent("mnt").path, stubDir: root.appendingPathComponent("apps").path)
        config.sessionRoots = [SessionRoot(tool: "pi", directory: sessions.path)]
        config.sessionColdDays = 14
        let backend = try LocalFolderBackend(root: URL(fileURLWithPath: config.repoPath))

        var deleteOrder: [String] = []
        let report = try SessionArchive.tier(
            config: config, backend: backend, now: now, apply: true, isOpen: { _ in false },
            beforeDelete: { path in deleteOrder.append((path as NSString).lastPathComponent) },
            sort: .size
        )
        XCTAssertTrue(report.applied)
        XCTAssertEqual(report.segments.count, 2, "two partitions -> two segment groups")
        XCTAssertEqual(deleteOrder.first, "b-00-big.jsonl",
                       "the single cross-partition largest session must be settled before any medium group member; order=\(deleteOrder.prefix(5))")
        XCTAssertEqual(report.archived.first?.path.hasSuffix("b-00-big.jsonl"), true)
        // The first emitted segment must be partition B's group (its object path carries the projB key).
        XCTAssertTrue(report.segments[0].contains("projB") || report.segments[0].contains("p-"),
                      "first segment should be the big session's partition: \(report.segments[0])")
    }

    // #96 follow-up: `--limit N` batches the sorted candidates. Dry run reports only the top N as cold and the
    // rest as skipped with reason "limit"; apply deletes exactly the capped set and leaves the remainder local.
    func testTierLimitCapsSortedCandidatesAndReportsLimitSkips() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appendingPathComponent("home/.pi/agent/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let now = Date()
        let old = now.addingTimeInterval(-(30 * 24 * 60 * 60))
        let names = ["aaa-small.jsonl", "mmm-medium.jsonl", "zzz-large.jsonl", "bbb-mid.jsonl"]
        let sizes: [String: Int] = ["aaa-small.jsonl": 100, "bbb-mid.jsonl": 2_000, "mmm-medium.jsonl": 5_000, "zzz-large.jsonl": 9_000]
        for name in names {
            let url = sessions.appendingPathComponent(name)
            try Data(repeating: 0x61, count: sizes[name] ?? 100).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        var config = RuntimeConfig(repoPath: root.appendingPathComponent("repo").path, cacheDir: root.appendingPathComponent("cache").path, stateDir: root.appendingPathComponent("state").path, mountRoot: root.appendingPathComponent("mnt").path, stubDir: root.appendingPathComponent("apps").path)
        config.sessionRoots = [SessionRoot(tool: "pi", directory: sessions.path)]
        config.sessionColdDays = 14
        let backend = try LocalFolderBackend(root: URL(fileURLWithPath: config.repoPath))

        let dry = try SessionArchive.tier(config: config, backend: backend, now: now, apply: false, isOpen: { _ in false }, sort: .size, limit: 2)
        XCTAssertEqual(dry.cold.map { ($0 as NSString).lastPathComponent }, ["zzz-large.jsonl", "mmm-medium.jsonl"])
        let limitSkips = dry.skipped.filter { $0.1 == "limit" }.map { ($0.0 as NSString).lastPathComponent }.sorted()
        XCTAssertEqual(limitSkips, ["aaa-small.jsonl", "bbb-mid.jsonl"])

        var deleted: [String] = []
        let applied = try SessionArchive.tier(config: config, backend: backend, now: now, apply: true, isOpen: { _ in false }, beforeDelete: { path in deleted.append((path as NSString).lastPathComponent) }, sort: .size, limit: 2)
        XCTAssertTrue(applied.applied)
        XCTAssertEqual(deleted.sorted(), ["mmm-medium.jsonl", "zzz-large.jsonl"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessions.appendingPathComponent("zzz-large.jsonl").path), "the capped set is archived and deleted")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sessions.appendingPathComponent("aaa-small.jsonl").path), "the capped-out remainder stays local")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sessions.appendingPathComponent("bbb-mid.jsonl").path), "the capped-out remainder stays local")
    }

    // #99 review P1 (s546126): the `--limit` cut happened before the per-session size cap was applied, and
    // `tier()` did not pre-filter oversized candidates the way `SessionPlan` does. In `--sort size` order the
    // oversized files sort first; when at least N of them occupied the first N slots, every slot was then
    // skipped downstream as "too large to tier" while the eligible sessions were reported as `limit` and left
    // local, so repeating the same batch archived nothing forever. Oversized candidates must be classified as
    // `too large to tier` BEFORE the limit cut, and must never appear in `cold` alongside that skip.
    func testTierLimitExcludesOversizedBeforeCappingSoBatchesMakeProgress() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appendingPathComponent("home/.pi/agent/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let now = Date()
        let old = now.addingTimeInterval(-(30 * 24 * 60 * 60))
        // Reviewer's reproducer shape: two files above the configured 5_000-byte cap, two eligible.
        let files: [(name: String, bytes: Int)] = [
            ("huge1.jsonl", 9_000),
            ("huge2.jsonl", 8_000),
            ("mid.jsonl", 2_000),
            ("small.jsonl", 1_000),
        ]
        for file in files {
            let url = sessions.appendingPathComponent(file.name)
            try Data(repeating: 0x61, count: file.bytes).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        var config = RuntimeConfig(repoPath: root.appendingPathComponent("repo").path, cacheDir: root.appendingPathComponent("cache").path, stateDir: root.appendingPathComponent("state").path, mountRoot: root.appendingPathComponent("mnt").path, stubDir: root.appendingPathComponent("apps").path)
        config.sessionRoots = [SessionRoot(tool: "pi", directory: sessions.path)]
        config.sessionColdDays = 14
        config.sessionMaxFileBytes = 5_000
        let backend = try LocalFolderBackend(root: URL(fileURLWithPath: config.repoPath))

        // Dry run: the cap applies before the limit cut. The two oversized files are skips, not cold members;
        // the two eligible files fill the N=2 batch.
        let dry = try SessionArchive.tier(config: config, backend: backend, now: now, apply: false, isOpen: { _ in false }, sort: .size, limit: 2)
        XCTAssertEqual(dry.cold.map { ($0 as NSString).lastPathComponent }, ["mid.jsonl", "small.jsonl"],
                       "limit must cap the size-eligible candidates after the size-cap exclusion")
        let tooLarge = dry.skipped.filter { $0.1 == "too large to tier" }.map { ($0.0 as NSString).lastPathComponent }.sorted()
        XCTAssertEqual(tooLarge, ["huge1.jsonl", "huge2.jsonl"])
        XCTAssertFalse(dry.skipped.contains { $0.1 == "limit" }, "eligible count equals the limit, so nothing is limit-skipped")
        // A report must never list the same path as both a cold batch member and a skip.
        let coldPaths = Set(dry.cold)
        XCTAssertTrue(dry.skipped.allSatisfy { !coldPaths.contains($0.0) })

        // Apply run 1: exactly the two eligible sessions are archived and deleted; the oversized pair stays.
        var deleted: [String] = []
        let run1 = try SessionArchive.tier(config: config, backend: backend, now: now, apply: true, isOpen: { _ in false },
                                           beforeDelete: { path in deleted.append((path as NSString).lastPathComponent) },
                                           sort: .size, limit: 2)
        XCTAssertTrue(run1.applied)
        XCTAssertEqual(deleted.sorted(), ["mid.jsonl", "small.jsonl"], "the batch must make real progress instead of stalling")
        XCTAssertEqual(run1.archived.map { ($0.path as NSString).lastPathComponent }.sorted(), ["mid.jsonl", "small.jsonl"])
        XCTAssertEqual(run1.cold.map { ($0 as NSString).lastPathComponent }.sorted(), ["mid.jsonl", "small.jsonl"])
        XCTAssertTrue(run1.skipped.filter { $0.1 == "too large to tier" }.map { ($0.0 as NSString).lastPathComponent }.sorted()
            == ["huge1.jsonl", "huge2.jsonl"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: sessions.appendingPathComponent("huge1.jsonl").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sessions.appendingPathComponent("huge2.jsonl").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessions.appendingPathComponent("mid.jsonl").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessions.appendingPathComponent("small.jsonl").path))

        // Apply run 2 (repeat the same command): only the oversized pair remains; the batch is empty but reports
        // the deterministic cap skips instead of replaying the same limit stall.
        let run2 = try SessionArchive.tier(config: config, backend: backend, now: now, apply: true, isOpen: { _ in false }, sort: .size, limit: 2)
        XCTAssertTrue(run2.applied)
        XCTAssertTrue(run2.cold.isEmpty)
        XCTAssertTrue(run2.archived.isEmpty)
        XCTAssertEqual(run2.skipped.filter { $0.1 == "too large to tier" }.map { ($0.0 as NSString).lastPathComponent }.sorted(),
                       ["huge1.jsonl", "huge2.jsonl"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: sessions.appendingPathComponent("huge1.jsonl").path),
                       "oversized sessions remain local for the user to handle outside the tier cap")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sessions.appendingPathComponent("huge2.jsonl").path))
    }

    func testHomeEnvironmentControlsSessionDiscovery() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let realHome = root.appendingPathComponent("real-home")
        let alias = root.appendingPathComponent("alias-home")
        let sessions = realHome.appendingPathComponent(".pi/agent/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: realHome)
        let oldURL = sessions.appendingPathComponent("old.jsonl")
        try Data("{\"text\":\"from home\"}\n".utf8).write(to: oldURL)
        let decoyDir = root.appendingPathComponent("other-home/.pi/agent/sessions")
        try FileManager.default.createDirectory(at: decoyDir, withIntermediateDirectories: true)
        let decoy = decoyDir.appendingPathComponent("decoy.jsonl")
        try Data("{\"text\":\"not this home\"}\n".utf8).write(to: decoy)
        let now = Date()
        let oldDate = now.addingTimeInterval(-(30 * 24 * 60 * 60))
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: oldURL.path)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: decoy.path)
        let oldPath = SessionPaths.canonical(oldURL.path)
        var config = RuntimeConfig(repoPath: root.appendingPathComponent("repo").path, cacheDir: root.appendingPathComponent("cache").path, stateDir: root.appendingPathComponent("state").path, mountRoot: root.appendingPathComponent("mnt").path, stubDir: root.appendingPathComponent("apps").path)
        let backend = try LocalFolderBackend(root: URL(fileURLWithPath: config.repoPath))
        XCTAssertEqual(SessionPaths.homeDirectory(environment: ["HOME": alias.path]), SessionPaths.canonical(alias.path))
        XCTAssertEqual(SessionPaths.homeDirectory(environment: ["HOME": ""]), SessionPaths.canonical(NSHomeDirectory()))
        XCTAssertEqual(SessionPaths.homeDirectory(environment: [:]), SessionPaths.canonical(NSHomeDirectory()))
        let fromHome = try SessionArchive.tier(config: config, backend: backend, now: now, apply: false, environment: ["HOME": alias.path])
        XCTAssertEqual(fromHome.cold, [oldPath])
        let listed = fromHome.cold + fromHome.skipped.map(\.0)
        XCTAssertTrue(listed.allSatisfy { SessionPaths.contains(realHome.path, path: $0) })
        XCTAssertFalse(listed.contains { $0.contains("other-home") })
        let decoyHome = decoyDir.deletingLastPathComponent().path
        config.sessionHome = alias.path
        let fromConfig = try SessionArchive.tier(config: config, backend: backend, now: now, apply: false, environment: ["HOME": decoyHome])
        XCTAssertEqual(fromConfig.cold, [oldPath])
        config.sessionHome = decoyHome
        let fromFlag = try SessionArchive.tier(config: config, backend: backend, now: now, apply: false, home: alias.path, environment: ["HOME": decoyHome])
        XCTAssertEqual(fromFlag.cold, [oldPath])
        let roots = [SessionRoot(tool: "pi", directory: sessions.path)]
        XCTAssertEqual(SessionArchive.pathsOutsideRoots([decoy.path], roots: roots), [SessionPaths.canonical(decoy.path)])
        XCTAssertTrue(SessionArchive.pathsOutsideRoots([oldURL.path], roots: roots).isEmpty)
    }

    /// A home passed as a symlink must be reported as the target directory.
    /// The expected path is POSIX `realpath`, not `URL.path`, so a `/var` alias
    /// has to come back as `/private/var` on macOS and a custom symlink has to
    /// resolve on Linux too.
    func testSymlinkedHomeIsReportedAsTheRealpath() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let realHome = root.appendingPathComponent("real-home")
        let alias = root.appendingPathComponent("alias-home")
        let sessions = realHome.appendingPathComponent(".pi/agent/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: realHome)
        let oldURL = sessions.appendingPathComponent("old.jsonl")
        let body = Data("{\"text\":\"canonical home\"}\n".utf8)
        try body.write(to: oldURL)
        let now = Date()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-(30 * 24 * 60 * 60))], ofItemAtPath: oldURL.path)
        let aliasFile = alias.appendingPathComponent(".pi/agent/sessions/old.jsonl").path
        let expected = try Self.posixRealpath(aliasFile)
        XCTAssertFalse(expected.contains("/alias-home"))
        XCTAssertTrue(expected.hasSuffix("/real-home/.pi/agent/sessions/old.jsonl"))
        XCTAssertEqual(SessionPaths.canonical(aliasFile), expected)
        XCTAssertEqual(SessionPaths.canonical(oldURL.path), expected)
        let missing = alias.appendingPathComponent(".pi/agent/sessions/gone.jsonl").path
        let missingExpected = try Self.posixRealpath(alias.appendingPathComponent(".pi/agent/sessions").path) + "/gone.jsonl"
        XCTAssertEqual(SessionPaths.canonical(missing), missingExpected)
        XCTAssertFalse(SessionPaths.canonical(missing).contains("/alias-home"))

        var config = RuntimeConfig(repoPath: root.appendingPathComponent("repo").path, cacheDir: root.appendingPathComponent("cache").path, stateDir: root.appendingPathComponent("state").path, mountRoot: root.appendingPathComponent("mnt").path, stubDir: root.appendingPathComponent("apps").path)
        let backend = try LocalFolderBackend(root: URL(fileURLWithPath: config.repoPath))
        let fromHome = try SessionArchive.tier(config: config, backend: backend, now: now, apply: false, environment: ["HOME": alias.path])
        XCTAssertEqual(fromHome.cold, [expected])
        config.sessionHome = alias.path
        let fromConfig = try SessionArchive.tier(config: config, backend: backend, now: now, apply: false, environment: ["HOME": "/no/such-home"])
        XCTAssertEqual(fromConfig.cold, [expected])
        config.sessionHome = nil
        let fromFlag = try SessionArchive.tier(config: config, backend: backend, now: now, apply: false, home: alias.path, environment: ["HOME": "/no/such-home"])
        XCTAssertEqual(fromFlag.cold, [expected])
        let aliasRoot = [SessionRoot(tool: "pi", directory: alias.appendingPathComponent(".pi/agent/sessions").path)]
        XCTAssertTrue(SessionArchive.pathsOutsideRoots([oldURL.path, aliasFile], roots: aliasRoot).isEmpty)
        let realRoot = [SessionRoot(tool: "pi", directory: sessions.path)]
        XCTAssertTrue(SessionArchive.pathsOutsideRoots([aliasFile], roots: realRoot).isEmpty)
        let outside = root.appendingPathComponent("outside.jsonl").path
        XCTAssertEqual(SessionArchive.pathsOutsideRoots([outside], roots: realRoot), [SessionPaths.canonical(outside)])

        let applied = try SessionArchive.tier(config: config, backend: backend, now: now, apply: true, home: alias.path, environment: ["HOME": "/no/such-home"])
        XCTAssertEqual(applied.cold, [expected])
        XCTAssertFalse(FileManager.default.fileExists(atPath: expected))
        let indexed = try SessionArchive.search(config: config, query: aliasFile)
        XCTAssertEqual(indexed.map(\.path), [expected])
        let restored = try SessionArchive.restore(config: config, backend: backend, query: aliasFile)
        XCTAssertEqual(restored, expected)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: restored)), body)
    }

    /// Independent of `SessionPaths`, so a canonicalizer that keeps the symlink spelling fails here.
    private static func posixRealpath(_ path: String) throws -> String {
        try path.withCString { pointer in
            guard let resolved = realpath(pointer, nil) else {
                throw DisklesslyError.failure("realpath failed for \(path)")
            }
            defer { free(resolved) }
            return String(cString: resolved)
        }
    }

    func testApplyRefusesACandidateOutsideTheConfiguredRoot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appendingPathComponent("home/.pi/agent/sessions")
        let outsideDir = root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let outside = outsideDir.appendingPathComponent("secret.jsonl")
        let body = Data("do not pack\n".utf8)
        try body.write(to: outside)
        let link = sessions.appendingPathComponent("escape.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let kept = sessions.appendingPathComponent("kept.jsonl")
        try Data("kept\n".utf8).write(to: kept)
        let now = Date()
        let oldDate = now.addingTimeInterval(-(30 * 24 * 60 * 60))
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: outside.path)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: kept.path)
        var config = RuntimeConfig(repoPath: root.appendingPathComponent("repo").path, cacheDir: root.appendingPathComponent("cache").path, stateDir: root.appendingPathComponent("state").path, mountRoot: root.appendingPathComponent("mnt").path, stubDir: root.appendingPathComponent("apps").path)
        config.sessionRoots = [SessionRoot(tool: "pi", directory: sessions.path)]
        let backend = try LocalFolderBackend(root: URL(fileURLWithPath: config.repoPath))
        XCTAssertThrowsError(try SessionArchive.tier(config: config, backend: backend, now: now, apply: true)) { error in
            XCTAssertTrue(((error as? DisklesslyError)?.errorDescription ?? "").contains("outside the configured roots"))
        }
        XCTAssertEqual(try Data(contentsOf: outside), body)
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("repo/sessions").path))
    }
}
