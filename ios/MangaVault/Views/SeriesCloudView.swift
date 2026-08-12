import SwiftUI

/// Per-series iCloud management: delete individual chapters or a whole range
/// to free the 2 GB cap. Deleted chapters re-download from source on demand.
struct SeriesCloudView: View {
    let slug: String
    let title: String

    private let cloud = CloudStore.shared
    @State private var chapters: [String] = []      // chapter dirs, sorted
    @State private var sizes: [String: Int64] = [:]
    @State private var fromIdx = 0
    @State private var toIdx = 0
    @State private var busy = false

    var body: some View {
        List {
            if chapters.count > 1 {
                Section("Delete a range") {
                    Picker("From", selection: $fromIdx) {
                        ForEach(chapters.indices, id: \.self) { Text(label(chapters[$0])).tag($0) }
                    }
                    Picker("To", selection: $toIdx) {
                        ForEach(chapters.indices, id: \.self) { Text(label(chapters[$0])).tag($0) }
                    }
                    Button(role: .destructive) { deleteRange() } label: {
                        HStack {
                            if busy { ProgressView() }
                            Text(rangeButtonLabel)
                        }
                    }.disabled(busy || fromIdx > toIdx)
                }
            }

            Section("\(chapters.count) chapters in iCloud · \(CloudGovernance.human(total))") {
                ForEach(chapters, id: \.self) { dir in
                    HStack {
                        Text(label(dir))
                        Spacer()
                        Text(CloudGovernance.human(sizes[dir] ?? 0))
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                }
                .onDelete { offsets in delete(offsets.map { chapters[$0] }) }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: refresh)
    }

    private var total: Int64 { sizes.values.reduce(0, +) }

    private var rangeButtonLabel: String {
        guard chapters.indices.contains(fromIdx), chapters.indices.contains(toIdx), fromIdx <= toIdx
        else { return "Delete range" }
        let n = toIdx - fromIdx + 1
        let bytes = (fromIdx...toIdx).reduce(Int64(0)) { $0 + (sizes[chapters[$1]] ?? 0) }
        return "Delete \(n) chapter\(n == 1 ? "" : "s") from iCloud (\(CloudGovernance.human(bytes)))"
    }

    private func refresh() {
        sizes = cloud.chapterUsage(of: slug)
        chapters = sizes.keys.sorted { sortKey($0) < sortKey($1) }
        fromIdx = 0
        toIdx = max(chapters.count - 1, 0)
    }

    private func deleteRange() {
        guard fromIdx <= toIdx else { return }
        delete(Array(chapters[fromIdx...toIdx]))
    }

    private func delete(_ dirs: [String]) {
        busy = true
        Task {
            await Task.detached { try? CloudStore.shared.deleteRange(slug: slug, chapterDirs: dirs) }.value
            busy = false
            refresh()
        }
    }

    // "ch-0001" -> "Ch. 1", "ch-0010.5" -> "Ch. 10.5", "oneshot-…" -> "Oneshot"
    private func label(_ dir: String) -> String {
        if dir.hasPrefix("oneshot") { return "Oneshot" }
        let n = dir.replacingOccurrences(of: "ch-", with: "")
        if let v = Double(n) {
            return v == v.rounded() ? "Ch. \(Int(v))" : "Ch. \(n)"
        }
        return dir
    }

    private func sortKey(_ dir: String) -> Double {
        Double(dir.replacingOccurrences(of: "ch-", with: "")) ?? -1
    }
}
