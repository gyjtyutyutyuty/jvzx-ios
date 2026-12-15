import SwiftUI

/// Editor de volcados: permite modificar el JSON o el TXT del objeto,
/// validarlo contra el esquema antes de aplicarlo, deshacer y comparar los
/// valores originales con los nuevos.
struct DumpEditorView: View {

    let object: AssetObject
    @ObservedObject var session: ObjectEditSession
    let unityVersion: String
    var onApplied: ([UInt8]) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var format: DumpFormat = .json
    @State private var text = ""
    @State private var baseline = ""
    @State private var preview = false
    @State private var previewLines: [String] = []
    @State private var query = ""
    @State private var matchLines: [Int] = []
    @State private var jump = 0
    @State private var message: BannerMessage?
    @State private var confirmDiscard = false
    @State private var busy = false

    private var hasLocalChanges: Bool { text != baseline }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                formatBar
                Divider().background(Theme.stroke)
                if preview {
                    CodeViewerView(lines: previewLines, format: format, query: query,
                                   jump: jump, matchLines: matchLines)
                } else {
                    editor
                }
                Divider().background(Theme.stroke)
                actionBar
            }
            .screenBackground()
            .navigationTitle("Editar · \(object.displayName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cerrar") {
                        if hasLocalChanges { confirmDiscard = true } else { dismiss() }
                    }
                    .foregroundColor(Theme.neon)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        togglePreview()
                    } label: {
                        Image(systemName: preview ? "square.and.pencil" : "textformat.abc.dottedunderline")
                            .foregroundColor(Theme.neon)
                    }
                }
            }
            .task(id: format) { load() }
            .sheet(item: $message) { item in
                BannerSheet(message: item)
            }
            .alert("¿Descartar los cambios sin aplicar?", isPresented: $confirmDiscard) {
                Button("Descartar", role: .destructive) { dismiss() }
                Button("Seguir editando", role: .cancel) {}
            } message: {
                Text("El texto modificado no se ha aplicado al objeto.")
            }
        }
    }

    // MARK: Barra de formato

    private var formatBar: some View {
        HStack(spacing: 8) {
            ForEach(DumpFormat.allCases) { option in
                Button {
                    guard format != option else { return }
                    format = option
                } label: {
                    Text(option.displayName)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(format == option ? .black : Theme.textDim)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(format == option ? Theme.neon : Theme.surfaceHigh)
                        )
                }
            }
            Spacer()
            Text("\(text.count) car.")
                .font(Theme.monoSmall)
                .foregroundColor(Theme.textDim)
            if hasLocalChanges {
                Text("sin aplicar")
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.warning)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: Editor

    private var editor: some View {
        VStack(spacing: 6) {
            if !preview {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Theme.textDim)
                    TextField("Buscar en el texto", text: $query)
                        .font(.system(size: 12))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button {
                        jumpToMatch()
                    } label: {
                        Text("Buscar")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Theme.neon)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.surfaceHigh))
                .padding(.horizontal, 10)
                .padding(.top, 6)
            }
            TextEditor(text: $text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Theme.text)
                .scrollContentBackground(.hidden)
                .background(Theme.background)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .padding(.horizontal, 6)
        }
    }

    // MARK: Acciones

    private var actionBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    validate()
                } label: {
                    Label("Validar", systemImage: "checkmark.shield")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(NeonButtonStyle())
                Button {
                    apply()
                } label: {
                    Label("Aplicar", systemImage: "arrow.down.circle")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(NeonButtonStyle(prominent: true))
                .disabled(busy || !hasLocalChanges)
            }
            HStack(spacing: 8) {
                Button {
                    session.undo()
                    afterEngineChange()
                } label: {
                    Label("Deshacer", systemImage: "arrow.uturn.backward")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(NeonButtonStyle())
                .disabled(session.undoDepth == 0)
                Button {
                    showChanges()
                } label: {
                    Label("Comparar", systemImage: "arrow.left.arrow.right")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(NeonButtonStyle())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.background)
    }

    // MARK: Lógica

    private func load() {
        let generator = DumpDocument(pathID: object.pathID,
                                     classID: object.classID,
                                     typeName: object.typeName,
                                     typeSignature: session.typeSignature,
                                     containerPath: object.containerPath,
                                     unityVersion: unityVersion,
                                     root: session.dump)
        let encoded = generator.encoded(as: format)
        text = encoded
        baseline = encoded
        previewLines = []
        query = ""
        matchLines = []
    }

    private func togglePreview() {
        if preview {
            preview = false
        } else {
            previewLines = DumpHighlighter.displayLines(for: text)
            preview = true
            jumpToMatch()
        }
    }

    private func jumpToMatch() {
        matchLines = DumpHighlighter.lineIndexes(matching: query, in: DumpHighlighter.displayLines(for: text))
        jump = 0
        if preview && matchLines.isEmpty && !query.isEmpty {
            message = BannerMessage(title: "Sin coincidencias",
                                    text: "No se encontró «\(query)» en el volcado.",
                                    isError: false)
        }
    }

    private func validate() {
        do {
            let parsed = try DumpDocument.parse(text, format: format)
            var detail = "El volcado es válido y declara \(parsed.values.count) campo(s)."
            if let signature = parsed.typeSignature {
                detail += signature == session.typeSignature
                    ? "\nLa firma del esquema coincide con el objeto."
                    : "\nLa firma del esquema NO coincide con la del objeto; la importación se rechazará."
            } else {
                detail += "\nEl volcado no declara firma de esquema."
            }
            message = BannerMessage(title: "Validación correcta", text: detail, isError: false)
        } catch {
            message = BannerMessage(title: "Volcado inválido", text: error.localizedDescription, isError: true)
        }
    }

    private func apply() {
        busy = true
        defer { busy = false }
        do {
            let report = try session.apply(text: text, format: format)
            onApplied(session.currentBytes)
            load()
            var detail = "Se aplicaron \(report.applied) campo(s) al objeto."
            if !report.warnings.isEmpty {
                detail += "\n\nAvisos:\n" + report.warnings.joined(separator: "\n")
            }
            detail += "\n\nGuarda el bundle con la pantalla de exportación para escribir el cambio en un archivo."
            message = BannerMessage(title: "Cambios aplicados", text: detail, isError: false)
        } catch {
            message = BannerMessage(title: "No se pudo aplicar", text: error.localizedDescription, isError: true)
        }
    }

    private func showChanges() {
        if session.changes.isEmpty {
            message = BannerMessage(title: "Sin cambios",
                                    text: "Los valores del objeto coinciden con el archivo de entrada.",
                                    isError: false)
            return
        }
        let summary = session.changes.prefix(40).map { change in
            "\(change.path)\n  \(change.oldValue) → \(change.newValue)"
        }.joined(separator: "\n\n")
        let extra = session.changes.count > 40 ? "\n\n… y \(session.changes.count - 40) cambio(s) más." : ""
        message = BannerMessage(title: "\(session.changes.count) cambio(s)",
                                text: summary + extra, isError: false)
    }

    private func afterEngineChange() {
        onApplied(session.currentBytes)
        load()
    }
}
