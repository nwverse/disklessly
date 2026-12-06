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
}
