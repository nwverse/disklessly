import Foundation

/// Ordering for `disklessly sessions --apply` candidate selection (#96).
///
/// - `age` (default): oldest modified session first, preserving the historical scan order for equal timestamps.
/// - `size`: largest session bytes first, so the biggest reclaimable space is archived earliest and a run stopped
///   mid-way still captures the largest savings.
public enum SessionSort: String, Equatable, Sendable {
    case age
    case size

    public static let `default`: SessionSort = .age

    /// Parses the `--sort` flag value case-insensitively, tolerating surrounding whitespace.
    public static func parse(_ raw: String) -> SessionSort? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "age": return .age
        case "size": return .size
        default: return nil
        }
    }
}

extension SessionTiering {
    /// Orders cold candidates for archiving. Both orders use the candidate path as a deterministic tie-break so
    /// repeated runs and tests see a stable sequence; the default `.age` order is oldest `modified` first.
    public static func sorted(_ candidates: [SessionCandidate], by sort: SessionSort) -> [SessionCandidate] {
        switch sort {
        case .age:
            return candidates.sorted { lhs, rhs in
                if lhs.modified != rhs.modified { return lhs.modified < rhs.modified }
                return lhs.path < rhs.path
            }
        case .size:
            return candidates.sorted { lhs, rhs in
                if lhs.size != rhs.size { return lhs.size > rhs.size }
                return lhs.path < rhs.path
            }
        }
    }
}

/// A snapshot of an in-progress sessions archive run for the TTY progress line (#96).
public struct SessionProgress: Equatable, Sendable {
    public var processed: Int
    public var total: Int
    public var bytesProcessed: Int64
    public var totalBytes: Int64

    public init(processed: Int, total: Int, bytesProcessed: Int64, totalBytes: Int64) {
        self.processed = processed
        self.total = total
        self.bytesProcessed = bytesProcessed
        self.totalBytes = totalBytes
    }

    /// Fraction of sessions processed in [0, 1]; a zero total reports 0.
    public var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(processed) / Double(total)))
    }

    /// Renders the issue's progress shape, e.g.
    /// `[========>               ] 412/1500 sessions, 8.0 / 22.0 GiB`.
    /// The bar is exactly `width` cells between the brackets; the fill uses `=` and a leading `>` head while
    /// incomplete, and all `=` when complete.
    public func renderBar(width: Int = 24) -> String {
        let cells = max(4, width)
        let filled = Int((fraction * Double(cells)).rounded(.down))
        let bar: String
        if processed >= total && total > 0 {
            bar = String(repeating: "=", count: cells)
        } else if filled <= 0 {
            bar = ">" + String(repeating: " ", count: cells - 1)
        } else if filled >= cells {
            bar = String(repeating: "=", count: cells)
        } else {
            bar = String(repeating: "=", count: filled - 1) + ">" + String(repeating: " ", count: cells - filled)
        }
        return "[\(bar)] \(processed)/\(total) sessions, \(SessionProgress.formatBytes(UInt64(max(0, bytesProcessed)))) / \(SessionProgress.formatBytes(UInt64(max(0, totalBytes))))"
    }

    /// Compact binary byte label with one decimal for KiB..TiB and integer bytes below 1 KiB.
    public static func formatBytes(_ bytes: UInt64) -> String {
        let units = ["B", "KiB", "MiB", "GiB", "TiB"]
        var value = Double(bytes)
        var unit = 0
        while value >= 1024 && unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        if unit == 0 { return "\(bytes) B" }
        return String(format: "%.1f %@", value, units[unit])
    }

    /// One plain log line for non-TTY sinks (launchd/cron/`nohup … > log`), e.g.
    /// `session progress: 412/1500 sessions, 8.0 / 22.0 GiB (27%)`. Unlike `renderBar` it carries no
    /// carriage return and is safe to append to a log file.
    public func renderLogLine() -> String {
        let percent = Int((fraction * 100).rounded())
        return "session progress: \(processed)/\(total) sessions, "
            + "\(SessionProgress.formatBytes(UInt64(max(0, bytesProcessed)))) / "
            + "\(SessionProgress.formatBytes(UInt64(max(0, totalBytes)))) (\(percent)%)"
    }
}

/// Routes `SessionProgress` callbacks to the right stderr rendering for the run's sink (#96 follow-up):
///
/// - **TTY**: one fixed-width bar rewritten with `\r`; a trailing newline is written exactly once when the run
///   reaches 100% or when `finish()` closes a bar left open by a thrown error, so the subsequent report/error
///   line never shares the bar's terminal line.
/// - **non-TTY**: plain newline-terminated log lines. The first callback announces the run; while running, a line
///   is emitted when at least `everySessions` sessions have been processed since the last line or `everySeconds`
///   wall time elapsed; the complete state always emits a final line. Redirected logs therefore stay readable
///   instead of empty for the whole run (the original #96 complaint).
///
/// The tier callback is invoked serially from the apply loop, so the mutable throttle state needs no locking.
/// Clock and output are injectable for tests.
public final class SessionProgressReporter {
    private let isTTY: Bool
    private let now: () -> Date
    private let write: (String) -> Void
    private let everySessions: Int
    private let everySeconds: TimeInterval

    private var lastBarWidth = 0
    private var lineClosed = false
    private var startAnnounced = false
    private var zeroTotalAnnounced = false
    private var lastEmittedProcessed = 0
    private var lastEmittedAt: Date

    public init(
        isTTY: Bool,
        now: @escaping () -> Date = Date.init,
        write: @escaping (String) -> Void = { line in
            FileHandle.standardError.write(Data(line.utf8))
        },
        everySessions: Int = 25,
        everySeconds: TimeInterval = 5
    ) {
        self.isTTY = isTTY
        self.now = now
        self.write = write
        self.everySessions = max(1, everySessions)
        self.everySeconds = max(0.1, everySeconds)
        self.lastEmittedAt = now()
    }

    /// Handle one progress snapshot from the archive run.
    public func report(_ progress: SessionProgress) {
        if isTTY {
            let bar = progress.renderBar()
            let width = bar.count
            let padding = String(repeating: " ", count: max(0, lastBarWidth - width))
            write("\r\(bar)\(padding)")
            lastBarWidth = width
            if progress.total > 0 && progress.processed >= progress.total {
                closeLine()
            }
            return
        }

        // Non-TTY: every emitted line is already newline-terminated.
        if progress.total == 0 {
            // A degenerate zero-total snapshot can be reported repeatedly (e.g. an empty candidate set whose
            // callback fires per stage); announce it once instead of emitting an unthrottled line per callback
            // (daily review P2 on #99).
            if !zeroTotalAnnounced {
                zeroTotalAnnounced = true
                write(progress.renderLogLine() + "\n")
            }
            return
        }
        let completed = progress.processed >= progress.total
        if !startAnnounced {
            startAnnounced = true
            lastEmittedProcessed = progress.processed
            lastEmittedAt = now()
            write(progress.renderLogLine() + "\n")
            return
        }
        if completed {
            lastEmittedProcessed = progress.processed
            lastEmittedAt = now()
            write(progress.renderLogLine() + "\n")
            return
        }
        let dueByCount = progress.processed - lastEmittedProcessed >= everySessions
        let dueByTime = now().timeIntervalSince(lastEmittedAt) >= everySeconds
        if dueByCount || dueByTime {
            lastEmittedProcessed = progress.processed
            lastEmittedAt = now()
            write(progress.renderLogLine() + "\n")
        }
    }

    /// Close any TTY bar still open (called when the run ends, including via a thrown error). Idempotent.
    public func finish() {
        if isTTY { closeLine() }
    }

    private func closeLine() {
        guard lastBarWidth > 0, !lineClosed else { return }
        lineClosed = true
        write("\n")
    }
}
