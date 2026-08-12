import SwiftUI

struct CloudView: View {
    @EnvironmentObject var store: LibraryStore
    @ObservedObject private var cache = CacheManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var backedUp: [String: [String]] = [:]
    @State private var sizes: [String: Int64] = [:]
    @State private var used: Int64 = 0
    @State private var backingUp = false
    @State private var status = ""

    private let cloud = CloudStore.shared

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if cache.iCloudAvailable {
                        Toggle("Back up to iCloud", isOn: Binding(
                            get: { cache.backupEnabled },
                            set: { cache.backupEnabled = $0 }))
                        usageBar
                    } else {
                        Label("iCloud isn't available", systemImage: "icloud.slash")
                            .foregroundStyle(Theme.muted)
                        Text("Sign into iCloud in the Settings app, and make sure iCloud Drive is on, to back up your library.")
                            .font(.footnote).foregroundStyle(Theme.muted)
                    }
                } header: { Text("iCloud backup") }

                if cache.iCloudAvailable {
                    Section {
                        Button {
                            Task { await backupEverything() }
                        } label: {
                            HStack {
                                if backingUp { ProgressView() }
                                Text(backingUp ? "Backing up…" : "Back up library now")
                            }
                        }.disabled(backingUp || !cache.backupEnabled)
                        if backingUp {
                            Button("Cancel", role: .cancel) { backingUp = false }
                        }
                        if !status.isEmpty {
                            Text(status).font(.footnote).foregroundStyle(Theme.muted)
                        }
                    }

                    Section("In iCloud — tap to manage chapters") {
                        if backedUp.isEmpty {
                            Text("Nothing backed up yet").foregroundStyle(Theme.muted)
                        }
                        ForEach(backedUp.keys.sorted(), id: \.self) { slug in
                            NavigationLink {
                                SeriesCloudView(slug: slug, title: title(slug))
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(title(slug))
                                    Text("\(backedUp[slug]?.count ?? 0) chapters · \(CloudGovernance.human(sizes[slug] ?? 0))")
                                        .font(.caption).foregroundStyle(Theme.muted)
                                }
                            }
                            .swipeActions {
                                Button(role: .destructive) { deleteSeries(slug) } label: {
                                    Label("Delete all", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("iCloud")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) {
                Button("Done") { dismiss() } } }
            .onAppear(perform: refresh)
            .refreshable { refresh() }
        }
    }

    private var usageBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.line)
                    Capsule().fill(used > Int64(Double(cache.folderCap) * 0.9) ? Color.orange : Theme.good)
                        .frame(width: geo.size.width * min(1, Double(used) / Double(cache.folderCap)))
                }
            }.frame(height: 6)
            Text("\(CloudGovernance.human(used)) of \(CloudGovernance.human(cache.folderCap)) used")
                .font(.caption).foregroundStyle(Theme.muted)
        }
    }

    private func title(_ slug: String) -> String {
        store.manga.first { $0.slug == slug }?.title ?? slug.replacingOccurrences(of: "-", with: " ").capitalized
    }

    private func refresh() {
        backedUp = cloud.backedUp()
        sizes = cloud.seriesUsage()
        used = cloud.folderUsedBytes()
    }

    private func deleteSeries(_ slug: String) {
        try? cloud.deleteSeries(slug: slug)
        refresh()
    }

    private func backupEverything() async {
        backingUp = true
        status = ""
        var count = 0
        outer: for m in store.manga {
            for ch in m.chapters {
                if !backingUp { break outer }
                guard !cache.isBackedUp(m.slug, ch.dir), cache.localExists(m.slug, ch.dir) else { continue }
                do {
                    try await cache.backup(slug: m.slug, chapter: ch)
                    count += 1
                    status = "Backed up \(count) — \(title(m.slug)) \(ch.label)"
                    refresh()
                } catch {
                    status = "\(error.localizedDescription) (backed up \(count) this run)"
                    backingUp = false
                    break outer
                }
            }
        }
        backingUp = false
        status = status.isEmpty ? "Everything is backed up." : status
        refresh()
    }
}
