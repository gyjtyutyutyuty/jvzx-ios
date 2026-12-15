import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class InspectorModel: ObservableObject {
    @Published var session: ObjectEditSession?
    @Published var unityVersion: String = ""
    @Published var error: String?
    @Published var noTypeTree = false
    @Published var loading = true
    @Published var dump: DumpNode?
}

/// Inspector de un objeto: propiedades, bytes, cambios y todas las acciones
/// (ver, editar, exportar e importar volcados, restaurar).
struct ObjectInspectorView: View {

    @ObservedObject var document: AssetDocument
    let object: AssetObject

    @StateObject private var model = InspectorModel()
    @State private var tab: InspectorTab = .properties
    @State private var expanded: Set<String> = []
    @State private var query = ""
    @State private var showViewer = false
    @State private var showEditor = false
    @State private var showImporter = false
    @State private var importFormat: DumpFormat = .json
    @State private var shareItem: SharedFile?
    @State private var banner: BannerMessage?
    @State private var confirmRestore = false
    @State private var hexText: String?

    enum InspectorTab: String, CaseIterable, Identifiable {
        case properties, bytes, changes
        var id: String { rawValue }
        var label: String {
            switch self {
            case .properties: return "Propiedades"
            case .bytes: return "Bytes"
            case .changes: return "Cambios"
            }
        }
    }

    private var isEdited: Bool { document.edits[object.id] != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                summary
                if let session = model.session {
                    actionRow(session: session)
                    if !session.roundTripSafe, let note = session.roundTripNote {
                        warningCard(note)
                    }
                    tabBar
                    switch tab {
                    case .properties: properties(session: session)
                    case .bytes: bytesCard(session: session)
                    case .changes: changesCard(session: session)
                    }
                } else if model.noTypeTree {
                    typeTreeMissingCard
                } else if let error = model.error {
                    warningCard("No se pudo interpretar el objeto: \(error)")
                } else if model.loading {
                    ProgressView().tint(Theme.neon).frame(maxWidth: .infinity).padding(.top, 30)
                }
            }
            .padding(14)
        }
        .screenBackground()
        .navigationTitle(object.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                actionMenu
            }
        }
        .task(id: object.id) { load() }
        .sheet(isPresented: $showViewer) {
            if let session = model.session {
                DumpViewerScreen(title: object.displayName,
                                 text: dumpText(session: session, format: .json),
                                 format: .json)
            }
        }
        .sheet(isPresented: $showEditor) {
            if let session = model.session {
                DumpEditorView(object: object, session: session, unityVersion: model.unityVersion) { bytes in
                    document.setBody(bytes, for: object)
                }
            }
        }
        .sheet(item: $shareItem) { item in
            ShareFileSheet(url: item.url, title: item.title)
        }
        .sheet(item: $banner) { message in
            BannerSheet(message: message)
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: importFormat == .json ? [.json, .text, .plainText] : [.text, .plainText],
                      allowsMultipleSelection: false) { result in
            handleImport(result)
        }
        .alert("¿Restaurar el objeto original?", isPresented: $confirmRestore) {
            Button("Restaurar", role: .destructive) {
                document.restore(object)
                load(force: true)
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Se descartan los cambios de este objeto y se recupera el contenido del archivo importado.")
        }
    }

    // MARK: Carga

    private func load(force: Bool = false) {
        if !force, model.session != nil { return }
        model.loading = true
        model.error = nil
        model.noTypeTree = false
        model.session = nil
        hexText = nil

        guard let file = document.file(for: object) else {
            model.error = "El objeto no pertenece a un contenedor legible."
            model.loading = false
            return
        }
        guard let entry = document.entry(for: object) else {
            model.error = "No se encontró la entrada del objeto en la tabla del contenedor."
            model.loading = false
            return
        }
        guard let tree = file.type(for: entry)?.tree else {
            model.noTypeTree = true
            model.loading = false
            return
        }
        let body = document.currentBody(for: object) ?? file.body(of: entry)
        do {
            let session = try ObjectEditSession(object: object, tree: tree, body: body,
                                                littleEndian: file.littleEndian)
            model.unityVersion = file.unityVersion
            model.session = session
            model.dump = session.dump
            expanded = ["\(tree.name)", "\(tree.name)/m_GameObject", "\(tree.name)/m_Name"]
        } catch {
            model.error = error.localizedDescription
        }
        model.loading = false
    }

    private func dumpText(session: ObjectEditSession, format: DumpFormat) -> String {
        DumpDocument(pathID: object.pathID,
                     classID: object.classID,
                     typeName: object.typeName,
                     typeSignature: session.typeSignature,
                     containerPath: object.containerPath,
                     unityVersion: model.unityVersion,
                     root: session.dump).encoded(as: format)
    }

    // MARK: Resumen

    private var summary: some View {
        Panel(title: object.typeName, subtitle: object.sizeLabel) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    StatChip(label: "ClassID", value: "\(object.classID)")
                    StatChip(label: "PathID", value: "\(object.pathID)")
                }
                HStack(spacing: 8) {
                    StatChip(label: "TypeTree", value: object.hasTypeTree ? "presente" : "ausente",
                             tint: object.hasTypeTree ? Theme.success : Theme.warning)
                    StatChip(label: "Estado", value: isEdited ? "modificado" : "original",
                             tint: isEdited ? Theme.warning : Theme.text)
                }
                Text(object.containerPath)
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.textDim)
                    .lineLimit(2)
            }
        }
    }

    private func warningCard(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(Theme.warning)
            Text(text)
                .font(.system(size: 12))
                .foregroundColor(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.warning.opacity(0.12))
        )
    }

    private var typeTreeMissingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            warningCard("Este objeto se serializó sin TypeTree, así que la app no puede interpretar sus campos (Unity los eliminó al compilar). "
                        + "Sí se puede exportar su contenido binario tal cual y reimportarlo sin cambios.")
            Button {
                exportRaw()
            } label: {
                Label("Exportar binario del objeto", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(NeonButtonStyle())
        }
    }

    // MARK: Acciones

    private var actionMenu: some View {
        Menu {
            Button {
                showViewer = true
            } label: {
                Label("Ver datos", systemImage: "doc.text.magnifyingglass")
            }
            Button {
                showEditor = true
            } label: {
                Label("Editar datos", systemImage: "square.and.pencil")
            }
            .disabled(model.session == nil)
            Divider()
            Button {
                exportDump(.text)
            } label: {
                Label("Exportar volcado TXT", systemImage: "arrow.up.doc")
            }
            Button {
                exportDump(.json)
            } label: {
                Label("Exportar volcado JSON", systemImage: "arrow.up.doc.text")
            }
            Button {
                importFormat = .text
                showImporter = true
            } label: {
                Label("Importar volcado TXT", systemImage: "arrow.down.doc")
            }
            Button {
                importFormat = .json
                showImporter = true
            } label: {
                Label("Importar volcado JSON", systemImage: "arrow.down.doc.text")
            }
            Divider()
            Button(role: .destructive) {
                confirmRestore = true
            } label: {
                Label("Restaurar original", systemImage: "arrow.counterclockwise")
            }
            .disabled(!isEdited)
        } label: {
            Image(systemName: "ellipsis.circle")
                .foregroundColor(Theme.neon)
        }
        .disabled(model.session == nil && !model.noTypeTree)
    }

    private func actionRow(session: ObjectEditSession) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    showViewer = true
                } label: {
                    Label("Ver datos", systemImage: "doc.text.magnifyingglass")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(NeonButtonStyle())
                Button {
                    showEditor = true
                } label: {
                    Label("Editar", systemImage: "square.and.pencil")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(NeonButtonStyle(prominent: true))
            }
            HStack(spacing: 8) {
                Button {
                    exportDump(.json)
                } label: {
                    Text("JSON").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(NeonButtonStyle())
                Button {
                    exportDump(.text)
                } label: {
                    Text("TXT").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(NeonButtonStyle())
                Button {
                    importFormat = .json
                    showImporter = true
                } label: {
                    Label("Importar", systemImage: "arrow.down.doc")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(NeonButtonStyle())
            }
        }
    }

    private func exportDump(_ format: DumpFormat) {
        guard let session = model.session else { return }
        let text = dumpText(session: session, format: format)
        do {
            let url = try FileExport.write(text: text, name: exportName, format: format)
            shareItem = SharedFile(url: url, title: "Volcado \(format.displayName) · \(object.displayName)")
        } catch {
            banner = BannerMessage(title: "No se pudo exportar", text: error.localizedDescription, isError: true)
        }
    }

    private func exportRaw() {
        guard let body = document.currentBody(for: object) else { return }
        do {
            let url = try FileExport.write(bytes: body, name: "\(exportName)_pathID\(object.pathID)", extension: "bin")
            shareItem = SharedFile(url: url, title: "Binario · \(object.displayName)")
        } catch {
            banner = BannerMessage(title: "No se pudo exportar", text: error.localizedDescription, isError: true)
        }
    }

    private var exportName: String {
        let base = object.name.isEmpty ? object.typeName : object.name
        let safe = base.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return "\(safe)_pathID\(object.pathID)"
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            banner = BannerMessage(title: "Importación cancelada",
                                   text: error.localizedDescription, isError: true)
        case .success(let urls):
            guard let url = urls.first, let session = model.session else { return }
            let format = importFormat
            do {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let text = try String(contentsOf: url, encoding: .utf8)
                let report = try session.apply(text: text, format: format)
                document.setBody(session.currentBytes, for: object)
                model.dump = session.dump
                var detail = "Se aplicaron \(report.applied) campo(s) del volcado \(format.displayName)."
                if !report.warnings.isEmpty {
                    detail += "\n\nAvisos:\n" + report.warnings.joined(separator: "\n")
                }
                banner = BannerMessage(title: "Volcado importado", text: detail, isError: false)
            } catch {
                banner = BannerMessage(title: "Volcado incompatible",
                                       text: error.localizedDescription, isError: true)
            }
        }
    }

    // MARK: Pestañas

    private var tabBar: some View {
        HStack(spacing: 6) {
            ForEach(InspectorTab.allCases) { option in
                Button {
                    tab = option
                } label: {
                    Text(option.label)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(tab == option ? .black : Theme.textDim)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(tab == option ? Theme.neon : Theme.surfaceHigh)
                        )
                }
            }
        }
    }

    private func properties(session: ObjectEditSession) -> some View {
        let tree = model.dump ?? session.dump
        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.textDim)
                TextField("Buscar propiedad o valor", text: $query)
                    .font(.system(size: 13))
                    .foregroundColor(Theme.text)
                    .autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(Theme.textDim)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surfaceHigh))

            Panel(title: "Árbol de tipos", subtitle: "\(tree.flattened().count) nodos") {
                PropertyTreeView(root: tree, query: query, expanded: $expanded)
            }
        }
    }

    private func bytesCard(session: ObjectEditSession) -> some View {
        Panel(title: "Contenido binario", subtitle: "\(session.currentBytes.count) bytes") {
            VStack(alignment: .leading, spacing: 8) {
                if let hexText {
                    Text(hexText)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(Theme.textDim)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ProgressView().tint(Theme.neon)
                }
            }
            .onAppear {
                if hexText == nil { hexText = HexPreview.text(for: session.currentBytes) }
            }
        }
    }

    private func changesCard(session: ObjectEditSession) -> some View {
        Panel(title: "Original frente a modificado", subtitle: "\(session.changes.count) cambio(s)") {
            VStack(alignment: .leading, spacing: 8) {
                if session.changes.isEmpty {
                    Text("Este objeto no tiene cambios respecto al archivo de entrada.")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textDim)
                } else {
                    ForEach(session.changes) { change in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(change.path)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundColor(Theme.neon)
                            HStack(alignment: .top, spacing: 6) {
                                Text(change.oldValue)
                                    .foregroundColor(Theme.textDim)
                                    .strikethrough()
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 9))
                                    .foregroundColor(Theme.textDim)
                                Text(change.newValue)
                                    .foregroundColor(Theme.success)
                            }
                            .font(.system(size: 11, design: .monospaced))
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 4)
                        Divider().background(Theme.stroke)
                    }
                }
                if session.undoDepth > 0 {
                    Button {
                        session.undo()
                        document.setBody(session.currentBytes, for: object)
                        model.dump = session.dump
                    } label: {
                        Label("Deshacer último cambio", systemImage: "arrow.uturn.backward")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(NeonButtonStyle())
                }
            }
        }
    }
}

// MARK: - Tipos auxiliares

struct SharedFile: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
}

struct BannerMessage: Identifiable {
    let id = UUID()
    let title: String
    let text: String
    let isError: Bool
}

enum FileExport {
    static func write(text: String, name: String, format: DumpFormat) throws -> URL {
        FileStore.ensureDirectories()
        let url = FileStore.exportsDirectory.appendingPathComponent("\(name).\(format.fileExtension)")
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            return url
        } catch {
            throw UnityError.io("No se pudo escribir «\(url.lastPathComponent)»: \(error.localizedDescription)")
        }
    }

    static func write(bytes: [UInt8], name: String, extension ext: String) throws -> URL {
        FileStore.ensureDirectories()
        let url = FileStore.exportsDirectory.appendingPathComponent("\(name).\(ext)")
        do {
            try Data(bytes).write(to: url, options: .atomic)
            return url
        } catch {
            throw UnityError.io("No se pudo escribir «\(url.lastPathComponent)»: \(error.localizedDescription)")
        }
    }
}
