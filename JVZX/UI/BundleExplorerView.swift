import SwiftUI

enum ObjectSort: String, CaseIterable, Identifiable {
    case pathID
    case name
    case type
    case size

    var id: String { rawValue }

    var label: String {
        switch self {
        case .pathID: return "PathID"
        case .name: return "Nombre"
        case .type: return "Tipo"
        case .size: return "Tamaño"
        }
    }
}

/// Explorador de los objetos internos de un bundle: búsqueda por nombre, tipo
/// o identificador, filtro por clase y orden. En horizontal muestra la lista y
/// el inspector a la vez; en vertical navega al inspector.
struct BundleExplorerView: View {

    @ObservedObject var document: AssetDocument
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var query = ""
    @State private var selectedType: String?
    @State private var sort: ObjectSort = .pathID
    @State private var selection: AssetObject.ID?
    @State private var showExport = false
    @State private var showContainerDetails = false

    /// Dos columnas en iPad y también en horizontal de iPhone, donde el ancho
    /// permite ver la lista y el inspector a la vez.
    private var isWide: Bool { sizeClass == .regular || verticalSizeClass == .compact }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().background(Theme.stroke)
            if isWide {
                HStack(spacing: 0) {
                    listPane
                        .frame(minWidth: 300, idealWidth: 360, maxWidth: 420)
                    Divider().background(Theme.stroke)
                    detailPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                listPane
            }
        }
        .screenBackground()
        .navigationTitle(document.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showExport = true
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .foregroundColor(Theme.neon)
                }
                .disabled(document.files.isEmpty)
            }
        }
        .sheet(isPresented: $showExport) {
            ExportView(document: document)
        }
        .sheet(isPresented: $showContainerDetails) {
            ContainerListSheet(document: document)
        }
    }

    // MARK: Cabecera

    private var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                StatChip(label: "Contenedor", value: document.bundle.signature)
                StatChip(label: "Versión", value: "\(document.bundle.version)")
                StatChip(label: "Compresión", value: document.bundle.compression.displayName)
            }
            HStack(spacing: 8) {
                StatChip(label: "Objetos", value: "\(document.objects.count)", tint: Theme.text)
                StatChip(label: "Contenedores", value: "\(document.containers.count)", tint: Theme.text)
                StatChip(label: "Editados",
                         value: "\(document.modifiedCount)",
                         tint: document.modifiedCount > 0 ? Theme.warning : Theme.text)
            }
            searchBar
            HStack(spacing: 8) {
                typeMenu
                sortMenu
                Spacer()
                if !document.skippedNodes.isEmpty {
                    Button {
                        showContainerDetails = true
                    } label: {
                        Label("\(document.skippedNodes.count)", systemImage: "exclamationmark.triangle.fill")
                            .font(Theme.monoSmall)
                            .foregroundColor(Theme.warning)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.background)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Theme.textDim)
            TextField("Buscar por nombre, tipo o PathID", text: $query)
                .font(.system(size: 13))
                .foregroundColor(Theme.text)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(Theme.textDim)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.surfaceHigh)
        )
    }

    private var typeMenu: some View {
        Menu {
            Button {
                selectedType = nil
            } label: {
                Label("Todos los tipos", systemImage: selectedType == nil ? "checkmark" : "square.grid.2x2")
            }
            Divider()
            ForEach(document.typeList, id: \.key) { entry in
                Button {
                    selectedType = entry.key
                } label: {
                    Text("\(entry.key)  (\(entry.count))")
                }
            }
        } label: {
            chipLabel(selectedType ?? "Todos los tipos", icon: "line.3.horizontal.decrease.circle")
        }
    }

    private var sortMenu: some View {
        Menu {
            ForEach(ObjectSort.allCases) { option in
                Button {
                    sort = option
                } label: {
                    Text(option.label)
                }
            }
        } label: {
            chipLabel("Orden: \(sort.label)", icon: "arrow.up.arrow.down")
        }
    }

    private func chipLabel(_ text: String, icon: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
            Text(text)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .lineLimit(1)
        }
        .foregroundColor(Theme.text)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Theme.surfaceHigh)
        )
    }

    // MARK: Lista

    private var listPane: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                if filteredObjects.isEmpty {
                    Text("Ningún objeto coincide con el filtro")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.textDim)
                        .padding(.top, 40)
                } else {
                    ForEach(filteredObjects) { object in
                        if isWide {
                            Button {
                                selection = object.id
                            } label: {
                                objectRow(object, selected: selection == object.id)
                            }
                            .buttonStyle(.plain)
                        } else {
                            NavigationLink {
                                ObjectInspectorView(document: document, object: object)
                            } label: {
                                objectRow(object, selected: false)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    private func objectRow(_ object: AssetObject, selected: Bool) -> some View {
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.neonSoft)
                    .frame(width: 30, height: 30)
                Image(systemName: ObjectIcon.symbol(for: object.typeName))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Theme.neon)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(object.displayName)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(object.typeName)
                        .foregroundColor(Theme.neon.opacity(0.85))
                    Text("·")
                    Text("PathID \(object.pathID)")
                    if document.edits[object.id] != nil {
                        Text("· editado")
                            .foregroundColor(Theme.warning)
                    }
                }
                .font(Theme.monoSmall)
                .foregroundColor(Theme.textDim)
                .lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(object.sizeLabel)
                .font(Theme.monoSmall)
                .foregroundColor(Theme.textDim)
            if !isWide {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Theme.textDim)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(selected ? Theme.neonSoft : Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(selected ? Theme.neon.opacity(0.55) : Theme.stroke, lineWidth: 1)
        )
    }

    private var detailPane: some View {
        Group {
            if let selection, let object = document.object(with: selection) {
                ObjectInspectorView(document: document, object: object)
            } else {
                EmptyStateView(icon: "sidebar.left",
                               title: "Selecciona un objeto",
                               message: "Elige un objeto de la lista para ver sus propiedades, editarlo o exportar su volcado.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .screenBackground()
            }
        }
    }

    // MARK: Datos filtrados

    private var filteredObjects: [AssetObject] {
        var list = document.objects
        if let selectedType {
            list = list.filter { $0.typeName == selectedType }
        }
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !needle.isEmpty {
            list = list.filter { object in
                object.name.lowercased().contains(needle)
                    || object.typeName.lowercased().contains(needle)
                    || String(object.pathID).contains(needle)
                    || String(object.classID) == needle
            }
        }
        switch sort {
        case .pathID:
            return list
        case .name:
            return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .type:
            return list.sorted { lhs, rhs in
                if lhs.typeName != rhs.typeName {
                    return lhs.typeName.localizedStandardCompare(rhs.typeName) == .orderedAscending
                }
                return lhs.pathID < rhs.pathID
            }
        case .size:
            return list.sorted { $0.byteSize > $1.byteSize }
        }
    }
}

enum ObjectIcon {
    static func symbol(for type: String) -> String {
        switch type {
        case "GameObject", "Prefab", "PrefabInstance": return "square.stack.3d.up"
        case "Transform", "RectTransform": return "move.3d"
        case "Mesh": return "cube.transparent"
        case "SkinnedMeshRenderer", "MeshRenderer", "Renderer": return "person.crop.square"
        case "Texture2D", "Texture", "Sprite", "Cubemap", "RenderTexture", "SpriteAtlas":
            return "photo"
        case "Material": return "paintpalette"
        case "Shader": return "chevron.left.forwardslash.chevron.right"
        case "TextAsset": return "doc.text"
        case "AudioClip": return "waveform"
        case "AnimationClip": return "figure.walk"
        case "Animator", "AnimatorController": return "figure.run"
        case "MonoBehaviour", "MonoScript", "ScriptableObject": return "curlybraces"
        case "Avatar": return "person.crop.circle"
        case "Font": return "textformat"
        default: return "shippingbox"
        }
    }
}

// MARK: - Detalle de contenedores

struct ContainerListSheet: View {
    let document: AssetDocument
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(document.containers) { container in
                        Panel(title: container.path,
                              subtitle: "\(container.objectCount) objetos") {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Unity \(container.unityVersion.isEmpty ? "desconocida" : container.unityVersion) · formato SerializedFile v\(container.fileVersion)")
                                    .font(Theme.monoSmall)
                                    .foregroundColor(Theme.textDim)
                            }
                        }
                    }
                    if !document.skippedNodes.isEmpty {
                        Panel(title: "Nodos no legibles", subtitle: "\(document.skippedNodes.count)") {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(Array(document.skippedNodes.enumerated()), id: \.offset) { _, text in
                                    Text(text)
                                        .font(Theme.monoSmall)
                                        .foregroundColor(Theme.warning)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }
            .screenBackground()
            .navigationTitle("Contenedores")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Cerrar") { dismiss() }
                        .foregroundColor(Theme.neon)
                }
            }
        }
    }
}
