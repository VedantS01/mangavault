import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject var store: LibraryStore
    @ObservedObject private var progress = ProgressStore.shared
    @State private var filter = ""
    @State private var showImporter = false
    @State private var showSearch = false
    @State private var showCloud = false
    @State private var importStatus: String?

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 16)]

    var shown: [Manifest] {
        filter.isEmpty ? store.manga
            : store.manga.filter { $0.title.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.manga.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        if let s = importStatus {
                            Text(s).font(.footnote).foregroundStyle(Theme.muted)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
                        }
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(shown) { m in
                                NavigationLink(value: m) { LibraryCard(manga: m) }
                                    .buttonStyle(.plain)
                            }
                        }
                        .padding()
                    }
                    .searchable(text: $filter, prompt: "Filter library")
                }
            }
            .background(Theme.bg)
            .navigationTitle("MangaVault")
            .navigationDestination(for: Manifest.self) { MangaDetailView(manga: $0) }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showCloud = true } label: { Image(systemName: "icloud") }
                    Button { showSearch = true } label: { Image(systemName: "magnifyingglass") }
                    Button { showImporter = true } label: { Image(systemName: "square.and.arrow.down") }
                }
            }
            .sheet(isPresented: $showSearch) { SearchView().environmentObject(store) }
            .sheet(isPresented: $showCloud) { CloudView().environmentObject(store) }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.zip, UTType(filenameExtension: "cbz") ?? .zip],
                          allowsMultipleSelection: true) { handleImport($0) }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "books.vertical").font(.system(size: 52)).foregroundStyle(Theme.muted)
            Text("Your library is empty").font(.title3.bold())
            Text("Import a manga pack (.zip) made with `mangavault pack`, or search & download.")
                .font(.subheadline).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center).padding(.horizontal, 40)
            HStack(spacing: 12) {
                Button { showSearch = true } label: { Label("Search", systemImage: "magnifyingglass") }
                    .buttonStyle(.borderedProminent)
                Button { showImporter = true } label: { Label("Import pack", systemImage: "square.and.arrow.down") }
                    .buttonStyle(.bordered)
            }
            if let s = importStatus { Text(s).font(.footnote).foregroundStyle(Theme.accent) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        importStatus = "Importing…"
        Task {
            do {
                for url in urls {
                    let didAccess = url.startAccessingSecurityScopedResource()
                    defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                    let title = try await PackImporter.importPack(at: url, into: store.root) { msg in
                        Task { @MainActor in importStatus = msg }
                    }
                    importStatus = "Imported \(title)"
                }
                store.reload()
            } catch {
                importStatus = "Import failed: \(error.localizedDescription)"
            }
        }
    }
}

struct LibraryCard: View {
    @EnvironmentObject var store: LibraryStore
    @ObservedObject private var progress = ProgressStore.shared
    let manga: Manifest

    var body: some View {
        let total = manga.chapters.count
        let read = progress.readCount(manga)
        let pct = total > 0 ? Double(read) / Double(total) : 0

        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Rectangle().fill(Theme.bg2)
                if let url = store.coverURL(manga) {
                    AsyncImage(url: url) { img in
                        img.resizable().aspectRatio(contentMode: .fill)
                    } placeholder: { ProgressView() }
                } else {
                    Image(systemName: "book.closed").font(.largeTitle).foregroundStyle(Theme.muted)
                }
            }
            .frame(height: 210).frame(maxWidth: .infinity).clipped()

            VStack(alignment: .leading, spacing: 5) {
                Text(manga.title).font(.subheadline.weight(.semibold))
                    .lineLimit(2).frame(height: 40, alignment: .top)
                Text("\(total) ch · \(read > 0 ? "\(Int(pct * 100))% read" : "unread")")
                    .font(.caption).foregroundStyle(Theme.muted)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.line)
                        Capsule().fill(Theme.good).frame(width: geo.size.width * pct)
                    }
                }.frame(height: 4)
            }
            .padding(10)
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
    }
}
