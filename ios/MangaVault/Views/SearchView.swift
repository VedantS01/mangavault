import SwiftUI

struct SearchView: View {
    @EnvironmentObject var store: LibraryStore
    @ObservedObject private var downloader = Downloader.shared
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var source = "weebcentral"
    @State private var results: [SearchResult] = []
    @State private var status = ""
    @State private var searching = false
    @State private var chaptersBySelection: [String: String] = [:]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("Search title…", text: $query)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .onSubmit { runSearch() }
                        Picker("", selection: $source) {
                            ForEach(Sources.all, id: \.self) { Text($0).tag($0) }
                        }.labelsHidden()
                    }
                    Button { runSearch() } label: {
                        HStack { if searching { ProgressView() }; Text("Search") }
                    }.disabled(query.isEmpty || searching)
                    if !status.isEmpty {
                        Text(status).font(.footnote).foregroundStyle(Theme.muted)
                    }
                }

                if !results.isEmpty {
                    Section("Results") {
                        ForEach(results) { r in resultRow(r) }
                    }
                }

                if !downloader.jobs.isEmpty {
                    Section("Downloads") {
                        ForEach(downloader.jobs) { job in
                            HStack {
                                Image(systemName: job.status == "done" ? "checkmark.circle.fill"
                                    : job.status == "error" ? "xmark.circle.fill" : "arrow.down.circle")
                                    .foregroundStyle(job.status == "done" ? Theme.good
                                        : job.status == "error" ? .red : Theme.accent)
                                VStack(alignment: .leading) {
                                    Text(job.title)
                                    Text(job.detail).font(.caption).foregroundStyle(Theme.muted)
                                }
                                Spacer()
                                if job.status == "running" {
                                    Button { downloader.cancel(job.id) } label: {
                                        Image(systemName: "stop.circle")
                                    }.buttonStyle(.borderless).foregroundStyle(Theme.muted)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Get manga")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) {
                Button("Done") { dismiss() } } }
            .onAppear {
                downloader.libraryRoot = store.root
                downloader.onLibraryChanged = { Task { @MainActor in store.reload() } }
            }
        }
    }

    private func resultRow(_ r: SearchResult) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: r.coverURL) { $0.resizable().aspectRatio(contentMode: .fill) }
                placeholder: { Color(Theme.bg2) }
                .frame(width: 42, height: 60).clipShape(RoundedRectangle(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 3) {
                Text(r.title).lineLimit(2)
                TextField("chapters: all", text: Binding(
                    get: { chaptersBySelection[r.id] ?? "" },
                    set: { chaptersBySelection[r.id] = $0 }))
                    .font(.caption).textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
            }
            Button {
                downloader.enqueue(source: source, result: r,
                                   chapters: chaptersBySelection[r.id])
            } label: { Image(systemName: "arrow.down.circle.fill").font(.title3) }
                .buttonStyle(.plain).foregroundStyle(Theme.accent)
        }
    }

    private func runSearch() {
        guard !query.isEmpty else { return }
        searching = true; status = "Searching \(source)…"; results = []
        Task {
            do {
                let r = try await Sources.make(source).search(query)
                results = r
                status = r.isEmpty ? "No results" : ""
            } catch {
                status = "Search failed: \(error.localizedDescription)"
            }
            searching = false
        }
    }
}
