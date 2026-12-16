import SwiftUI
import UIKit
import CoreFoundation

// MARK: - Documento JSON genérico

/// Árbol de solo lectura para archivos JSON que no son bundles de Unity:
/// volcados de AssetStudio/AssetXinder, exportaciones de materiales, manifiestos.
struct JSONNode: Identifiable, Hashable {
    let id: String
    let key: String
    let path: String
    let kind: String
    let value: String?
    let children: [JSONNode]

    var isLeaf: Bool { children.isEmpty }

    var displayValue: String? { value }
}

final class JSONDocument {
    let url: URL
    let root: JSONNode?
    let rows: [JSONNode]
    let byteCount: Int
    let parseError: String?

    init(url: URL) {
        self.url = url
        let data = (try? Data(contentsOf: url)) ?? Data()
        self.byteCount = data.count

        guard !data.isEmpty else {
            self.root = nil
            self.rows = []
            self.parseError = "El archivo está vacío."
            return
        }
        do {
            let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            let root = JSONDocument.build(object, key: url.lastPathComponent, path: "")
            self.root = root
            var flat: [JSONNode] = []
            JSONDocument.flatten(root, into: &flat)
            self.rows = flat
            self.parseError = nil
        } catch {
            self.root = nil
            self.rows = []
            self.parseError = "JSON no válido: \(error.localizedDescription)"
        }
    }

    private static func build(_ any: Any, key: String, path: String) -> JSONNode {
        let currentPath = path.isEmpty ? key : "\(path)/\(key)"
        if let dictionary = any as? [String: Any] {
            let children = dictionary.keys.sorted().map { childKey in
                build(dictionary[childKey] as Any, key: childKey, path: currentPath)
            }
            return JSONNode(id: currentPath, key: key, path: currentPath, kind: "objeto",
                            value: "\(dictionary.count) campo(s)", children: children)
        }
        if let array = any as? [Any] {
            let children = array.enumerated().map { index, element in
                build(element, key: "[\(index)]", path: currentPath)
            }
            return JSONNode(id: currentPath, key: key, path: currentPath, kind: "lista",
                            value: "\(array.count) elemento(s)", children: children)
        }
        if let string = any as? String {
            return JSONNode(id: currentPath, key: key, path: currentPath, kind: "texto",
                            value: string, children: [])
        }
        if let number = any as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return JSONNode(id: currentPath, key: key, path: currentPath, kind: "bool",
                                value: number.boolValue ? "true" : "false", children: [])
            }
            return JSONNode(id: currentPath, key: key, path: currentPath, kind: "número",
                            value: number.stringValue, children: [])
        }
        if any is NSNull {
            return JSONNode(id: currentPath, key: key, path: currentPath, kind: "nulo",
                            value: "null", children: [])
        }
        return JSONNode(id: currentPath, key: key, path: currentPath, kind: "desconocido",
                        value: String(describing: any), children: [])
    }

    private static func flatten(_ node: JSONNode, into result: inout [JSONNode]) {
        result.append(node)
        for child in node.children { flatten(child, into: &result) }
    }
}

// MARK: - Pantalla

struct JSONViewerScreen: View {

    let entry: LibraryEntry
    @StateObject private var store = JSONStore()
    @State private var query = ""
    @State private var copied: String?

    var body: some View {
        VStack(spacing: 0) {
            if let document = store.document {
                if let error = document.parseError {
                    EmptyStateView(icon: "exclamationmark.triangle",
                                   title: "JSON no válido",
                                   message: error)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    header(document)
                    Divider().background(Theme.stroke)
                    list(document)
                }
            } else {
                ProgressView().tint(Theme.neon)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .screenBackground()
        .navigationTitle(entry.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                ShareLink(item: entry.id) {
                    Image(systemName: "square.and.arrow.up")
                        .foregroundColor(Theme.neon)
                }
            }
        }
        .task(id: entry.id) {
            store.load(url: entry.id)
        }
    }

    private func header(_ document: JSONDocument) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                StatChip(label: "Formato", value: "JSON")
                StatChip(label: "Nodos", value: "\(document.rows.count)")
                StatChip(label: "Tamaño",
                         value: ByteCountFormatter.string(fromByteCount: Int64(document.byteCount),
                                                          countStyle: .file))
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.textDim)
                TextField("Buscar clave o valor", text: $query)
                    .font(.system(size: 13))
                    .foregroundColor(Theme.text)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(Theme.textDim)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surfaceHigh))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.background)
    }

    private func list(_ document: JSONDocument) -> some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(filtered(document)) { node in
                    Button {
                        if let value = node.value {
                            UIPasteboard.general.string = value
                            copied = node.path
                        }
                    } label: {
                        row(node)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    private func row(_ node: JSONNode) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(node.path)
                .font(Theme.monoSmall)
                .foregroundColor(node.isLeaf ? Theme.text : Theme.neon)
                .lineLimit(1)
            if let value = node.value {
                HStack(spacing: 6) {
                    Text(value)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(Theme.textDim)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if copied == node.path {
                        Text("copiado")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(Theme.success)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.surface))
    }

    private func filtered(_ document: JSONDocument) -> [JSONNode] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return document.rows }
        return document.rows.filter { node in
            node.path.lowercased().contains(needle)
                || (node.value?.lowercased().contains(needle) ?? false)
        }
    }
}

@MainActor
final class JSONStore: ObservableObject {
    @Published var document: JSONDocument?

    func load(url: URL) {
        guard document == nil || document?.url != url else { return }
        document = nil
        let loaded = JSONDocument(url: url)
        document = loaded
    }
}
