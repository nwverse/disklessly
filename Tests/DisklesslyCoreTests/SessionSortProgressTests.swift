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

    func testRenderLogLineIsPlainAndPercentaged() {
        let p = SessionProgress(processed: 412, total: 1500, bytesProcessed: 8_000_000_000, totalBytes: 22_000_000_000)
        let line = p.renderLogLine()
        XCTAssertTrue(line.hasPrefix("session progress: 412/1500 sessions, "), line)
        XCTAssertTrue(line.contains(" (27%)"), line)
        XCTAssertFalse(line.contains("\r"), "log lines must not carry carriage returns")
        let done = SessionProgress(processed: 10, total: 10, bytesProcessed: 10, totalBytes: 10)
        XCTAssertTrue(done.renderLogLine().hasSuffix(" (100%)"))
    }

    // MARK: SessionProgressReporter

    /// Reference sink so the reporter's write closure and the test assertions observe the same array
    /// (a plain `var` captured by a closure would be boxed separately from a tuple value copy).
    private final class WriteSink {
        var lines: [String] = []
    }

    private func makeReporter(isTTY: Bool, everySessions: Int = 25, everySeconds: TimeInterval = 5)
        -> (reporter: SessionProgressReporter, sink: WriteSink, advance: (TimeInterval) -> Void) {
        var current = Date(timeIntervalSince1970: 1_000_000)
        let sink = WriteSink()
        let reporter = SessionProgressReporter(
            isTTY: isTTY,
            now: { current },
            write: { sink.lines.append($0) },
            everySessions: everySessions,
            everySeconds: everySeconds
        )
        return (reporter, sink, { delta in current = current.addingTimeInterval(delta) })
    }

    func testNonTTYEmitsInitialThrottledAndFinalLogLines() {
        let rig = makeReporter(isTTY: false, everySessions: 10, everySeconds: 5)
        let r = rig.reporter
        // First snapshot (the 0/total announcement) always emits.
        r.report(SessionProgress(processed: 0, total: 100, bytesProcessed: 0, totalBytes: 1000))
        XCTAssertEqual(rig.sink.lines.count, 1)
        XCTAssertTrue(rig.sink.lines[0].hasPrefix("session progress: 0/100"), rig.sink.lines[0])
        XCTAssertTrue(rig.sink.lines[0].hasSuffix("\n"))
        // A small count and no elapsed time is throttled.
        r.report(SessionProgress(processed: 3, total: 100, bytesProcessed: 30, totalBytes: 1000))
        XCTAssertEqual(rig.sink.lines.count, 1)
        // Crossing the session count threshold emits.
        r.report(SessionProgress(processed: 10, total: 100, bytesProcessed: 100, totalBytes: 1000))
        XCTAssertEqual(rig.sink.lines.count, 2)
        XCTAssertTrue(rig.sink.lines[1].contains("10/100"))
        // Time threshold emits even with few sessions.
        rig.advance(6)
        r.report(SessionProgress(processed: 12, total: 100, bytesProcessed: 120, totalBytes: 1000))
        XCTAssertEqual(rig.sink.lines.count, 3)
        XCTAssertTrue(rig.sink.lines[2].contains("12/100"))
        // Completion always emits a final line even if throttled.
        r.report(SessionProgress(processed: 100, total: 100, bytesProcessed: 1000, totalBytes: 1000))
        XCTAssertEqual(rig.sink.lines.count, 4)
        XCTAssertTrue(rig.sink.lines[3].contains("100/100") && rig.sink.lines[3].contains("(100%)"))
        // finish() is a no-op for non-TTY (lines are already closed).
        r.finish()
        XCTAssertEqual(rig.sink.lines.count, 4)
    }

    func testNonTTYZeroTotalEmitsOneLine() {
        let rig = makeReporter(isTTY: false)
        rig.reporter.report(SessionProgress(processed: 0, total: 0, bytesProcessed: 0, totalBytes: 0))
        XCTAssertEqual(rig.sink.lines.count, 1)
        XCTAssertTrue(rig.sink.lines[0].contains("0/0"))
    }

    // Daily review P2 on #99: a zero-total snapshot reported on every callback must not emit an unthrottled
    // log line per callback; the degenerate state is announced once.
    func testNonTTYRepeatedZeroTotalEmitsOnlyOneLine() {
        let rig = makeReporter(isTTY: false)
        let zero = SessionProgress(processed: 0, total: 0, bytesProcessed: 0, totalBytes: 0)
        for _ in 0..<10 {
            rig.reporter.report(zero)
        }
        XCTAssertEqual(rig.sink.lines.count, 1, "repeated zero-total callbacks must be throttled to one announcement")
        XCTAssertTrue(rig.sink.lines[0].contains("0/0"))
    }

    func testTTYWritesBarWithCarriageReturnAndClosesOnceOnCompletion() {
        let rig = makeReporter(isTTY: true)
        let r = rig.reporter
        r.report(SessionProgress(processed: 1, total: 3, bytesProcessed: 1, totalBytes: 3))
        XCTAssertEqual(rig.sink.lines.count, 1)
        XCTAssertTrue(rig.sink.lines[0].hasPrefix("\r["), rig.sink.lines[0])
        XCTAssertFalse(rig.sink.lines[0].hasSuffix("\n"), "incomplete bar must not close the line")
        // The completion snapshot writes the final bar, then closeLine() writes exactly one newline as a
        // separate sink call (the reporter's write closure is the raw stderr writer).
        r.report(SessionProgress(processed: 3, total: 3, bytesProcessed: 3, totalBytes: 3))
        XCTAssertEqual(rig.sink.lines.count, 3)
        XCTAssertTrue(rig.sink.lines[1].hasPrefix("\r[") && rig.sink.lines[1].contains("3/3"), rig.sink.lines[1])
        XCTAssertEqual(rig.sink.lines[2], "\n", "completion writes exactly one closing newline")
        // finish() after completion must not add a second newline.
        r.finish()
        XCTAssertEqual(rig.sink.lines.count, 3)
    }

    func testTTYShorterFrameClearsThePreviousByteLabel() {
        let rig = makeReporter(isTTY: true)
        let mebibyte: Int64 = 1_048_576
        let totalBytes = 1025 * mebibyte
        let before = SessionProgress(processed: 2, total: 3, bytesProcessed: 1023 * mebibyte, totalBytes: totalBytes)
        let final = SessionProgress(processed: 3, total: 3, bytesProcessed: totalBytes, totalBytes: totalBytes)
        rig.reporter.report(before)
        rig.reporter.report(final)
        rig.reporter.finish()

        var screen = ""
        for frame in rig.sink.lines where frame.hasPrefix("\r") {
            let text = frame.dropFirst()
            screen = String(text) + screen.dropFirst(text.count)
        }
        XCTAssertEqual(screen.trimmingCharacters(in: .whitespaces), final.renderBar())
        XCTAssertEqual(rig.sink.lines.filter { $0 == "\n" }.count, 1)
    }

    func testTTYFinishClosesAnOpenBarAfterAnError() {
        let rig = makeReporter(isTTY: true)
        let r = rig.reporter
        r.report(SessionProgress(processed: 2, total: 9, bytesProcessed: 2, totalBytes: 9))
        XCTAssertEqual(rig.sink.lines.count, 1)
        // The run throws mid-way; the CLI's defer calls finish().
        r.finish()
        XCTAssertEqual(rig.sink.lines.count, 2)
        XCTAssertEqual(rig.sink.lines[1], "\n")
        r.finish()
        XCTAssertEqual(rig.sink.lines.count, 2, "finish is idempotent")
    }
}
