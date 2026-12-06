import XCTest
import DisklesslyCore

final class SessionSortProgressTests: XCTestCase {
    private func candidate(_ path: String, size: UInt64, modified: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> SessionCandidate {
        SessionCandidate(path: path, tool: "pi", size: size, modified: modified, open: false, preview: "")
    }

    func testSortSizeDescendingWithPathTieBreak() {
        let a = candidate("/h/small.jsonl", size: 100)
        let b = candidate("/h/large.jsonl", size: 9_000_000_000)
        let c = candidate("/h/medium.jsonl", size: 5_000_000)
        let tied1 = candidate("/h/a-tie.jsonl", size: 1_000)
        let tied2 = candidate("/h/b-tie.jsonl", size: 1_000)

        let sorted = SessionTiering.sorted([a, b, c, tied2, tied1], by: .size)
        XCTAssertEqual(sorted.map(\.path), [
            "/h/large.jsonl",
            "/h/medium.jsonl",
            "/h/a-tie.jsonl",
            "/h/b-tie.jsonl",
            "/h/small.jsonl",
        ])
    }

    func testSortAgeOldestFirstWithPathTieBreak() {
        let old = candidate("/h/old.jsonl", size: 10, modified: Date(timeIntervalSince1970: 1_000))
        let recent = candidate("/h/recent.jsonl", size: 10, modified: Date(timeIntervalSince1970: 2_000))
        let tieA = candidate("/h/a-tie.jsonl", size: 10, modified: Date(timeIntervalSince1970: 1_500))
        let tieB = candidate("/h/b-tie.jsonl", size: 10, modified: Date(timeIntervalSince1970: 1_500))

        let sorted = SessionTiering.sorted([recent, old, tieB, tieA], by: .age)
        XCTAssertEqual(sorted.map(\.path), [
            "/h/old.jsonl",
            "/h/a-tie.jsonl",
            "/h/b-tie.jsonl",
            "/h/recent.jsonl",
        ])
    }

    func testSortDefaultIsAgeAndEmptyIsStable() {
        XCTAssertEqual(SessionSort.default, .age)
        XCTAssertTrue(SessionTiering.sorted([], by: .size).isEmpty)
    }

    func testSortParsesFlagValues() {
        XCTAssertEqual(SessionSort(rawValue: "size"), .size)
        XCTAssertEqual(SessionSort(rawValue: "age"), .age)
        XCTAssertNil(SessionSort(rawValue: "newest"))
        XCTAssertEqual(SessionSort.parse("SIZE"), .size)
        XCTAssertEqual(SessionSort.parse(" Age "), .age)
        XCTAssertNil(SessionSort.parse("biggest"))
    }

    func testProgressLineMatchesIssueShape() {
        let progress = SessionProgress(processed: 412, total: 1500, bytesProcessed: Int64(8 * 1024 * 1024 * 1024), totalBytes: Int64(22 * 1024 * 1024 * 1024))
        let line = progress.renderBar(width: 24)
        XCTAssertTrue(line.hasPrefix("["), line)
        XCTAssertTrue(line.contains("] 412/1500 sessions"), line)
        XCTAssertTrue(line.contains("8.0 GiB / 22.0 GiB"), line)
        // The bar carries a fill marker and stays within the fixed width.
        let bar = line.split(separator: "]", maxSplits: 1).first ?? ""
        XCTAssertEqual(bar.count, 25) // "[" + 24 cells
        XCTAssertTrue(bar.contains(">"))
        // Fraction 412/1500 ≈ 0.275 -> 6 filled cells: five "=" plus the ">" head.
        XCTAssertTrue(line.hasPrefix("[=====>"), line)
    }

    func testProgressLineCompleteAndZeroTotal() {
        let done = SessionProgress(processed: 3, total: 3, bytesProcessed: 300, totalBytes: 300)
        let line = done.renderBar(width: 10)
        XCTAssertTrue(line.contains("3/3 sessions"), line)
        XCTAssertTrue(line.hasPrefix("[==========]"), line)
        let zero = SessionProgress(processed: 0, total: 0, bytesProcessed: 0, totalBytes: 0)
        XCTAssertTrue(zero.renderBar(width: 10).contains("0/0 sessions"))
    }

    func testFormatBytesUnits() {
        XCTAssertEqual(SessionProgress.formatBytes(0), "0 B")
        XCTAssertEqual(SessionProgress.formatBytes(512), "512 B")
        XCTAssertEqual(SessionProgress.formatBytes(1_536), "1.5 KiB")
        XCTAssertEqual(SessionProgress.formatBytes(1_048_576), "1.0 MiB")
        XCTAssertEqual(SessionProgress.formatBytes(8_200_000_000), "7.6 GiB")
        XCTAssertEqual(SessionProgress.formatBytes(22_400_000_000), "20.9 GiB")
    }
}
