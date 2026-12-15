import SwiftUI

/// Árbol de propiedades de un objeto. Los nodos se expanden bajo demanda para
/// que un Mesh con miles de vértices no bloquee la interfaz.
struct PropertyTreeView: View {

    let root: DumpNode
    let query: String
    @Binding var expanded: Set<String>

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            rows(for: root, depth: 0)
        }
    }

    private func matching(_ node: DumpNode) -> Bool {
        guard !query.isEmpty else { return true }
        let needle = query.lowercased()
        if node.path.lowercased().contains(needle) { return true }
        if node.type.lowercased().contains(needle) { return true }
        if let value = node.value, value.displayText.lowercased().contains(needle) { return true }
        return false
    }

    private func rows(for node: DumpNode, depth: Int) -> AnyView {
        if node.children.isEmpty {
            guard matching(node) || !query.isEmpty else { return AnyView(EmptyView()) }
            return AnyView(leafRow(node, depth: depth))
        }
        let visible = query.isEmpty ? node.children
            : node.children.filter { subtree($0, contains: query.lowercased()) }
        if !query.isEmpty && visible.isEmpty && !matching(node) {
            return AnyView(EmptyView())
        }
        return AnyView(branch(node, visible: visible, depth: depth))
    }

    private func subtree(_ node: DumpNode, contains needle: String) -> Bool {
        if matching(node) { return true }
        for child in node.children where subtree(child, contains: needle) { return true }
        return false
    }

    private func branch(_ node: DumpNode, visible: [DumpNode], depth: Int) -> some View {
        let isOpen = Binding<Bool>(
            get: { expanded.contains(node.path) || (!query.isEmpty && !visible.isEmpty) },
            set: { value in
                if value { expanded.insert(node.path) } else { expanded.remove(node.path) }
            })
        return DisclosureGroup(isExpanded: isOpen) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(visible.enumerated()), id: \.offset) { _, child in
                    rows(for: child, depth: depth + 1)
                }
            }
            .padding(.leading, 8)
        } label: {
            HStack(spacing: 6) {
                Text(node.name)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
                Text(node.type)
                    .font(.system(size: 10, weight: .regular, design: .monospaced))
                    .foregroundColor(Theme.textDim)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(node.children.count)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(Theme.textDim)
            }
            .padding(.vertical, 3)
        }
        .accentColor(Theme.neon)
    }

    private func leafRow(_ node: DumpNode, depth: Int) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(node.name)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(Theme.neon.opacity(0.9))
                .lineLimit(1)
            Text(node.type)
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(Theme.textDim)
            Spacer(minLength: 6)
            Text(node.value?.displayText ?? "—")
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(valueColor(node.value))
                .multilineTextAlignment(.trailing)
                .lineLimit(3)
                .truncationMode(.middle)
        }
        .padding(.vertical, 3)
    }

    private func valueColor(_ value: DumpScalar?) -> Color {
        switch value {
        case .text: return Theme.success
        case .blob: return Theme.warning
        case .boolean: return Theme.neon
        case .floating, .integer, .unsigned, .count: return Theme.text
        case .none: return Theme.textDim
        }
    }
}

/// Vista hexadecimal del cuerpo de un objeto, con desplazamiento y ASCII.
enum HexPreview {
    static func text(for bytes: [UInt8], limit: Int = 16_384) -> String {
        let slice = bytes.count > limit ? Array(bytes.prefix(limit)) : bytes
        var lines: [String] = []
        var offset = 0
        while offset < slice.count {
            let end = min(offset + 16, slice.count)
            let chunk = slice[offset..<end]
            var hex = ""
            var ascii = ""
            for (index, byte) in chunk.enumerated() {
                if index == 8 { hex += " " }
                hex += String(format: "%02X ", byte)
                ascii += (byte >= 32 && byte < 127) ? String(UnicodeScalar(byte)) : "."
            }
            while hex.count < 50 { hex += " " }
            lines.append(String(format: "%08X  %@ %@", offset, hex, ascii))
            offset = end
        }
        if slice.count < bytes.count {
            lines.append("… \(bytes.count - slice.count) bytes más (vista limitada a \(limit) bytes)")
        }
        return lines.joined(separator: "\n")
    }
}
