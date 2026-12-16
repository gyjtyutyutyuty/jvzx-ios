import SwiftUI

enum CompressionChoice: String, CaseIterable, Identifiable {
    case original
    case none
    case lzma
    case lz4
    case lz4hc

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: return "Compresión original"
        case .none: return "Sin compresión"
        case .lzma: return "LZMA"
        case .lz4: return "LZ4"
        case .lz4hc: return "LZ4HC"
        }
    }

    var detail: String {
        switch self {
        case .original: return "Conserva la compresión de la cabecera del bundle de entrada."
        case .none: return "Bloques sin comprimir: tamaño mayor, lectura más rápida."
        case .lzma: return "Máxima compresión. Requiere decodificador LZMA al cargar."
        case .lz4: return "Compresión rápida y equilibrada."
        case .lz4hc: return "Más comprimido que LZ4, a costa de velocidad al empaquetar."
        }
    }

    var compression: CompressionType? {
        switch self {
        case .original: return nil
        case .none: return CompressionType.none
        case .lzma: return CompressionType.lzma
        case .lz4: return CompressionType.lz4
        case .lz4hc: return CompressionType.lz4hc
        }
    }

    var fileSuffix: String {
        switch self {
        case .original: return "original"
        case .none: return "none"
        case .lzma: return "lzma"
        case .lz4: return "lz4"
        case .lz4hc: return "lz4hc"
        }
    }
}

@MainActor
final class ExportModel: ObservableObject {
    @Published var running = false
    @Published var progress: Double = 0
    @Published var stage = "Listo para exportar"
    @Published var report: ExportReport?
    @Published var error: String?

    func run(document: AssetDocument, choice: CompressionChoice, fileName: String) {
        guard !running else { return }
        running = true
        report = nil
        error = nil
        progress = 0
        stage = "Reconstruyendo objetos"

        let directory = FileStore.exportsDirectory
        let compression = choice.compression

        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let result = try BundleExporter.export(document: document,
                                                       compression: compression,
                                                       to: directory,
                                                       fileName: fileName) { value in
                    Task { @MainActor [weak self] in
                        self?.progress = min(max(value, 0), 1)
                        self?.stage = value < 0.3 ? "Reconstruyendo objetos"
                            : (value < 0.85 ? "Comprimiendo bloques" : "Verificando integridad")
                    }
                }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.report = result
                    self.running = false
                    self.progress = 1
                    self.stage = result.verification.ok ? "Exportado y verificado" : "Exportado con avisos"
                }
            } catch {
                let message = error.localizedDescription
                await MainActor.run { [weak self] in
                    self?.error = message
                    self?.running = false
                    self?.stage = "Error al exportar"
                }
            }
        }
    }
}

/// Pantalla de exportación: elige el modo de compresión, reconstruye el bundle
/// con las ediciones aplicadas, verifica el resultado releyéndolo y ofrece el
/// archivo para compartir o guardar.
struct ExportView: View {

    @ObservedObject var document: AssetDocument
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = ExportModel()
    @State private var choice: CompressionChoice = .original

    private var baseName: String {
        let name = document.name
        let stem = (name as NSString).deletingPathExtension
        return stem.isEmpty ? "bundle" : stem
    }

    private var fileName: String {
        // Se conserva la extensión original: un .assets exportado sigue siendo
        // .assets y un bundle sin extensión recibe .bundle.
        let ext = document.url.pathExtension
        let suffix = ext.isEmpty ? "bundle" : ext
        return "\(baseName)_\(choice.fileSuffix).\(suffix)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    modePanel
                    if model.running || model.report != nil || model.error != nil {
                        statusPanel
                    }
                    if let report = model.report {
                        sizesPanel(report)
                        verificationPanel(report)
                        if !report.notes.isEmpty { notesPanel(report) }
                        sharePanel(report)
                    }
                    infoPanel
                }
                .padding(14)
            }
            .screenBackground()
            .navigationTitle("Exportar bundle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cerrar") { dismiss() }
                        .foregroundColor(Theme.neon)
                }
            }
        }
    }

    private var modePanel: some View {
        Panel(title: "Modo de compresión", subtitle: document.bundle.compression.displayName) {
            VStack(spacing: 6) {
                ForEach(CompressionChoice.allCases) { option in
                    Button {
                        choice = option
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: choice == option ? "largecircle.fill.circle" : "circle")
                                .foregroundColor(choice == option ? Theme.neon : Theme.textDim)
                                .font(.system(size: 15))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.title)
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .foregroundColor(Theme.text)
                                Text(option.detail)
                                    .font(.system(size: 11))
                                    .foregroundColor(Theme.textDim)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(choice == option ? Theme.neonSoft : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(model.running)
                }
                Button {
                    model.run(document: document, choice: choice, fileName: fileName)
                } label: {
                    Label(model.running ? "Exportando…" : "Exportar y verificar",
                          systemImage: "square.and.arrow.down")
                }
                .buttonStyle(NeonButtonStyle(prominent: true))
                .disabled(model.running)
                .padding(.top, 4)
            }
        }
    }

    private var statusPanel: some View {
        Panel(title: "Progreso", subtitle: model.stage) {
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: model.progress)
                    .tint(Theme.neon)
                Text("\(Int(model.progress * 100)) %")
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.textDim)
                if let error = model.error {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func sizesPanel(_ report: ExportReport) -> some View {
        Panel(title: "Tamaños", subtitle: report.compression.displayName) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    StatChip(label: "Original", value: bytes(report.originalSize), tint: Theme.text)
                    StatChip(label: "Exportado", value: bytes(report.exportedSize), tint: Theme.neon)
                }
                HStack(spacing: 8) {
                    StatChip(label: "Diferencia",
                             value: "\(report.differenceLabel)",
                             tint: report.byteDifference <= 0 ? Theme.success : Theme.warning)
                    StatChip(label: "Tiempo",
                             value: String(format: "%.2f s", report.duration),
                             tint: Theme.textDim)
                }
                if report.byteDifference != 0 {
                    Text("El tamaño exacto del original no se puede conservar: el bundle se reempaqueta en bloques de 128 KiB y la compresión no produce el mismo flujo que el empaquetador original. La diferencia real es de \(report.differenceLabel).")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Copia del original conservada junto al archivo exportado (\(report.url.lastPathComponent).original).")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func verificationPanel(_ report: ExportReport) -> some View {
        Panel(title: "Integridad",
              subtitle: report.verification.ok ? "correcta" : "con problemas") {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: report.verification.ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(report.verification.ok ? Theme.success : Theme.warning)
                    Text(report.verification.summary)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(report.verification.issues.prefix(6).enumerated()), id: \.offset) { _, issue in
                    Text("· \(issue)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !report.verification.issues.isEmpty {
                    Text("No compartas este archivo si hay diferencias: significa que la relectura no reprodujo los mismos datos.")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func notesPanel(_ report: ExportReport) -> some View {
        Panel(title: "Notas del empaquetado") {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(report.notes.enumerated()), id: \.offset) { _, note in
                    Text("· \(note)")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func sharePanel(_ report: ExportReport) -> some View {
        VStack(spacing: 8) {
            ShareLink(item: report.url) {
                Label("Compartir o guardar en Archivos", systemImage: "square.and.arrow.up")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.neon))
                    .foregroundColor(.black)
            }
            Text(report.url.lastPathComponent)
                .font(Theme.monoSmall)
                .foregroundColor(Theme.neon)
            if document.modifiedCount == 0 {
                Text("No hay objetos modificados: el archivo se reconstruye con los mismos datos (la compresión y el troceado en bloques de 128 KiB pueden cambiar el tamaño).")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textDim)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var infoPanel: some View {
        Panel(title: "Qué hace la exportación") {
            VStack(alignment: .leading, spacing: 5) {
                Text("· Reconstruye cada SerializedFile con los objetos editados y conserva intactos los que no se tocaron.")
                Text("· El bundle de entrada nunca se sobrescribe: se escribe uno nuevo y se guarda una copia del original.")
                Text("· Después de escribir, vuelve a abrir el archivo y compara objeto por objeto antes de darlo por bueno.")
                Text("· El contenedor se reparte en bloques de 128 KiB, así que conservar el tamaño exacto del original no siempre es posible; cuando no lo es, se indica en esta pantalla.")
            }
            .font(.system(size: 11))
            .foregroundColor(Theme.textDim)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func bytes(_ value: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .file)
    }
}
