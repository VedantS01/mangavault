import Foundation

/// Storage guard for the iCloud backing layer: a hard cap on the MangaVault
/// folder so it never eats the account. Pure/deterministic, so the upload
/// decision is testable without touching iCloud. Sizes are bytes.
struct CloudGovernance {
    /// Hard cap on the MangaVault iCloud folder.
    var folderCap: Int64 = 2 * 1_073_741_824          // 2 GiB
    /// Warn when the remaining headroom under the cap drops below this.
    var warnHeadroom: Int64 = 200 * 1_048_576         // 200 MB

    enum Verdict: Equatable {
        case ok(warning: String?)
        case refuseCap(usedGB: Double)
    }

    /// May `uploadSize` be backed up, given current folder usage?
    func decide(uploadSize: Int64, folderUsed: Int64) -> Verdict {
        if folderUsed + uploadSize > folderCap {
            return .refuseCap(usedGB: Double(folderUsed) / 1_073_741_824)
        }
        let remaining = folderCap - (folderUsed + uploadSize)
        if remaining < warnHeadroom {
            let capGB = Double(folderCap) / 1_073_741_824
            return .ok(warning: String(format: "iCloud backup near its %.0f GB cap", capGB))
        }
        return .ok(warning: nil)
    }

    static func human(_ n: Int64) -> String {
        let gb = Double(n) / 1_073_741_824
        if gb >= 1 { return String(format: "%.2f GB", gb) }
        return String(format: "%.0f MB", Double(n) / 1_048_576)
    }
}
