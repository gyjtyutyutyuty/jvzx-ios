import SwiftUI
import UniformTypeIdentifiers

@main
struct JVZXApp: App {
    var body: some Scene {
        WindowGroup {
            LibraryView()
                .preferredColorScheme(.dark)
                .tint(Theme.neon)
        }
    }
}

// MARK: - Biblioteca

struct LibraryView: View {
    @StateObject private var library = LibraryStore()
    @State private var showImporter = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if library.entries.isEmpty {
                    EmptyStateView(icon: "shippingbox",
                                   title: "Sin AssetBundles",
                                   message: "Importa un archivo UnityFS, UnityRaw o UnityWeb desde la app Archivos para inspeccionar sus objetos.")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            ForEach(library.entries) { entry in
                                NavigationLink(value: entry) {
                                    row(for: entry)
                                }
                                .listRowBackground(Theme.surface)
                            }
                            .onDelete { offsets in
                                for index in offsets { library.delete(library.entries[index]) }
                            }
                        } header: {
                            Text("\(library.entries.count) bundle(s)")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .foregroundColor(Theme.textDim)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .screenBackground()
            .navigationTitle("JVZ X")
            .navigationDestination(for: LibraryEntry.self) { entry in
                EntryScreen(entry: entry)
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showImporter = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .foregroundColor(Theme.neon)
                    }
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.data, .item],
                          allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): library.importFiles(urls)
                case .failure(let error): errorMessage = error.localizedDescription
                }
            }
            .alert("No se pudo importar", isPresented: Binding(
                get: { errorMessage != nil || library.lastError != nil },
                set: { if !$0 { errorMessage = nil; library.lastError = nil } })) {
                Button("Cerrar", role: .cancel) { errorMessage = nil; library.lastError = nil }
            } message: {
                Text(errorMessage ?? library.lastError ?? "")
            }
        }
    }

    private func row(for entry: LibraryEntry) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Theme.neonSoft)
                    .frame(width: 42, height: 42)
                Image(systemName: entry.isJSONDump ? "curlybraces" : "cube.transparent")
                    .foregroundColor(entry.isJSONDump ? Theme.warning : Theme.neon)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
                Text("\(entry.sizeLabel) · \(entry.dateLabel)")
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.textDim)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(Theme.textDim)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Carga de un bundle

struct EntryScreen: View {
    let entry: LibraryEntry

    var body: some View {
        if entry.isJSONDump {
            JSONViewerScreen(entry: entry)
        } else {
            BundleScreen(entry: entry)
        }
    }
}

@MainActor
final class BundleLoader: ObservableObject {
    @Published var document: AssetDocument?
    @Published var error: String?
    @Published var progress: AssetDocument.LoadProgress?

    func load(url: URL) {
        document = nil
        error = nil
        progress = AssetDocument.LoadProgress(stage: "Abriendo archivo", fraction: 0)

        Task.detached(priority: .userInitiated) {
            do {
                let document = try AssetDocument.load(url: url) { update in
                    Task { @MainActor [weak self] in
                        self?.progress = update
                    }
                }
                await MainActor.run { [document] in
                    self.document = document
                    self.progress = nil
                }
            } catch {
                let message = error.localizedDescription
                await MainActor.run {
                    self.error = message
                    self.progress = nil
                }
            }
        }
    }
}

struct BundleScreen: View {
    let entry: LibraryEntry
    @StateObject private var loader = BundleLoader()

    var body: some View {
        Group {
            if let document = loader.document {
                BundleExplorerView(document: document)
            } else if let error = loader.error {
                VStack(spacing: 16) {
                    EmptyStateView(icon: "exclamationmark.triangle",
                                   title: "No se pudo abrir",
                                   message: error)
                    Button("Reintentar") { loader.load(url: entry.id) }
                        .buttonStyle(NeonButtonStyle(prominent: true))
                        .padding(.horizontal, 40)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 18) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .scaleEffect(1.3)
                        .tint(Theme.neon)
                    Text(loader.progress?.stage ?? "Preparando")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundColor(Theme.text)
                    ProgressView(value: loader.progress?.fraction ?? 0)
                        .tint(Theme.neon)
                        .frame(maxWidth: 260)
                    Text(String(format: "%.0f %%", (loader.progress?.fraction ?? 0) * 100))
                        .font(Theme.monoSmall)
                        .foregroundColor(Theme.textDim)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .screenBackground()
        .navigationTitle(entry.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: entry.id) {
            if loader.document == nil, loader.error == nil {
                loader.load(url: entry.id)
            }
        }
    }
}
