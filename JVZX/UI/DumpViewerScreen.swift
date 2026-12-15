import SwiftUI

/// Visor de volcados de solo lectura con resaltado de sintaxis y búsqueda que
/// salta entre coincidencias.
struct DumpViewerScreen: View {

    let title: String
    let text: String
    let format: DumpFormat

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var lines: [String] = []
    @State private var matchLines: [Int] = []
    @State private var jump = 0
    @State private var shareItem: SharedFile?
    @State private var isPreparing = true

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchBar
                Divider().background(Theme.stroke)
                if isPreparing {
                    ProgressView().tint(Theme.neon)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    CodeViewerView(lines: lines, format: format, query: query,
                                   jump: jump, matchLines: matchLines)
                }
            }
            .screenBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cerrar") { dismiss() }
                        .foregroundColor(Theme.neon)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        do {
                            let url = try FileExport.write(text: text, name: sanitized, format: format)
                            shareItem = SharedFile(url: url, title: "Volcado \(format.displayName)")
                        } catch {
                            // Sin acción: el volcado ya está visible y se puede copiar.
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .foregroundColor(Theme.neon)
                    }
                }
            }
            .task(id: title) { prepare() }
            .sheet(item: $shareItem) { item in
                ShareFileSheet(url: item.url, title: item.title)
            }
        }
    }

    private var sanitized: String {
        title.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Theme.textDim)
            TextField("Buscar en el volcado", text: $query)
                .font(.system(size: 13))
                .foregroundColor(Theme.text)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit { search() }
            if !query.isEmpty {
                Text("\(matchLines.isEmpty ? 0 : (jump % max(matchLines.count, 1)) + 1)/\(matchLines.count)")
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.textDim)
                Button { step(-1) } label: {
                    Image(systemName: "chevron.up").foregroundColor(Theme.neon)
                }
                Button { step(1) } label: {
                    Image(systemName: "chevron.down").foregroundColor(Theme.neon)
                }
            }
            Button {
                search()
            } label: {
                Text("Buscar")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.neon)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Theme.background)
    }

    private func step(_ delta: Int) {
        guard !matchLines.isEmpty else { return }
        jump += delta
    }

    private func prepare() {
        guard isPreparing else { return }
        let raw = DumpHighlighter.displayLines(for: text)
        lines = raw
        isPreparing = false
    }

    private func search() {
        let found = DumpHighlighter.lineIndexes(matching: query, in: lines)
        matchLines = found
        jump = 0
    }
}

// MARK: - Hojas compartidas

struct ShareFileSheet: View {
    let url: URL
    var title: String = "Archivo generado"

    @Environment(\.dismiss) private var dismiss

    private var sizeLabel: String {
        let size = (try? Data(contentsOf: url).count) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 40))
                .foregroundColor(Theme.success)
                .neonGlow(0.25)
            Text(title)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundColor(Theme.text)
                .multilineTextAlignment(.center)
            VStack(spacing: 4) {
                Text(url.lastPathComponent)
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.neon)
                Text(sizeLabel)
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.textDim)
            }
            ShareLink(item: url) {
                Label("Compartir o guardar en Archivos", systemImage: "square.and.arrow.up")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.neon))
                    .foregroundColor(.black)
            }
            Button("Cerrar") { dismiss() }
                .buttonStyle(NeonButtonStyle())
        }
        .padding(24)
        .presentationDetents([.medium])
        .screenBackground()
    }
}

struct BannerSheet: View {
    let message: BannerMessage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: message.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundColor(message.isError ? Theme.warning : Theme.success)
                        .font(.system(size: 22))
                    Text(message.title)
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundColor(Theme.text)
                }
                Text(message.text)
                    .font(.system(size: 13))
                    .foregroundColor(message.isError ? Theme.text : Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Cerrar") { dismiss() }
                    .buttonStyle(NeonButtonStyle(prominent: true))
            }
            .padding(22)
        }
        .presentationDetents([.medium, .large])
        .screenBackground()
    }
}
