import Foundation

/// Arnés de pruebas del motor de JVZ X.
///
/// Se ejecuta sin interfaz gráfica (`swift run JVZXEngineCLI` o el binario
/// compilado), abre AssetBundles reales generados por el oráculo de Python,
/// enumera y edita objetos, exporta en todos los modos de compresión, vuelve a
/// abrir el resultado y compara byte a byte. También valida el códec LZMA
/// contra los flujos de referencia que produce Python.

@main
struct EngineTests {

    static var failures = 0
    static var checks = 0

    static let workDirectory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["JVZX_TEST_DIR"] ?? "/tmp/jt")
    static var fixturesDirectory: URL { workDirectory.appendingPathComponent("fixtures") }
    static var outputDirectory: URL { workDirectory.appendingPathComponent("out") }
    static var lzmaDirectory: URL { workDirectory.appendingPathComponent("lzma") }

    static func check(_ condition: Bool, _ message: String) {
        checks += 1
        if condition {
            print("  PASS  \(message)")
        } else {
            failures += 1
            print("  FAIL  \(message)")
        }
    }

    static func main() async {
        print("JVZ X · pruebas del motor")
        print("directorio de trabajo: \(workDirectory.path)")
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        hashTests()
        lzmaTests()
        await bundleTests()
        realFileTests()

        print("")
        print("RESULTADO: \(checks - failures)/\(checks) comprobaciones correctas")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: Huella SHA-256

    static func hashTests() {
        print("\n[1] SHA-256")
        check(SHA256.hexDigest([]) ==
              "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
              "vector vacío")
        check(SHA256.hexDigest([UInt8]("abc".utf8)) ==
              "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
              "vector \"abc\"")
        let long = [UInt8](String(repeating: "a", count: 1_000_000).utf8)
        check(SHA256.hexDigest(long) ==
              "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0",
              "vector de un millón de bytes")
    }

    // MARK: LZMA

    static func lzmaTests() {
        print("\n[2] LZMA (propio, sin dependencias)")

        // Las muestras de referencia las genera Python (gen_fixtures.py), de
        // modo que el codificador y el descompresor se comparan con una
        // implementación independiente en ambos sentidos.
        let names = ["empty", "one", "text", "random", "zeros"]
        for name in names {
            let plainURL = lzmaDirectory.appendingPathComponent("plain_\(name).bin")
            guard let plainData = try? Data(contentsOf: plainURL) else {
                check(false, "falta la muestra \(name) (ejecuta gen_fixtures.py)")
                continue
            }
            let data = [UInt8](plainData)
            let packed = LZMAEncoder.compress(data)
            let restored = try? LZMADecoder.decompress(packed, expectedSize: data.count)
            check(restored == data,
                  "ida y vuelta \(name): \(data.count) B → \(packed.count) B")

            try? Data(packed).write(to: outputDirectory.appendingPathComponent("swift_\(name).bin"))

            let pythonURL = lzmaDirectory.appendingPathComponent("python_\(name).bin")
            if let raw = try? Data(contentsOf: pythonURL) {
                let decoded = try? LZMADecoder.decompress([UInt8](raw), expectedSize: data.count)
                check(decoded == data, "flujo generado por Python \(name) (\(raw.count) B)")
            }
        }
    }

    // MARK: Bundles

    static func bundleTests() async {
        print("\n[3] Contenedores UnityFS / UnityRaw")
        let names = ["none.bundle", "lz4.bundle", "lz4hc.bundle", "lzma.bundle",
                     "multinode.bundle", "legacy.raw"]
        var documents: [String: AssetDocument] = [:]

        for name in names {
            let url = fixturesDirectory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else {
                check(false, "\(name): falta la fixture (ejecuta gen_fixtures.py)")
                continue
            }
            do {
                let document = try AssetDocument.load(url: url, progress: { _ in })
                documents[name] = document
                check(!document.objects.isEmpty,
                      "\(name): \(document.bundle.signature) v\(document.bundle.version), "
                      + "\(document.containers.count) contenedor(es), \(document.objects.count) objeto(s), "
                      + "compresión \(document.bundle.compression.displayName)")
                for object in document.objects.prefix(4) {
                    print("        · \(object.classID) \(object.typeName) pathID=\(object.pathID) "
                          + "«\(object.name)» \(object.byteSize) B")
                }
            } catch {
                check(false, "\(name): \(error.localizedDescription)")
            }
        }

        guard let reference = documents["lz4.bundle"] else {
            check(false, "sin bundle de referencia para exportar")
            return
        }

        // Nombres y valores conocidos de la fixture
        print("\n[4] Lectura de propiedades")
        if let gameObject = reference.objects.first(where: { $0.typeName == "GameObject" }) {
            check(gameObject.name == "Player", "nombre del GameObject = «\(gameObject.name)»")
            check(gameObject.hasTypeTree, "el objeto trae TypeTree")
            if let file = reference.file(for: gameObject),
               let tree = file.type(for: file.objects.first(where: { $0.pathID == gameObject.pathID }) ?? SerializedObjectEntry())?.tree,
               let body = reference.originalBody(for: gameObject),
               let dump = try? TypeTreeCoding.readObject(tree: tree, data: body, littleEndian: file.littleEndian).root {
                let flat = Dictionary(uniqueKeysWithValues: dump.flattened().map { ($0.path, $0.value?.displayText ?? "") })
                check(flat["GameObject/m_Layer"] == "8", "m_Layer = 8")
                check(flat["GameObject/m_Tag"] == "0", "m_Tag = 0")
                check(flat["GameObject/m_IsActive"] == "true", "m_IsActive = true")
                check(flat["GameObject/m_Flags"] == "200", "m_Flags = 200")
                check(flat["GameObject/m_Scale"] == "1.25", "m_Scale = 1.25")
                check(flat["GameObject/m_Component/[0]/m_PathID"] == "4",
                      "referencia m_Component[0] = 4")
                check(flat["GameObject/m_Component/[1]/m_PathID"] == "5",
                      "referencia m_Component[1] = 5")
            } else {
                check(false, "no se pudo volcar el GameObject")
            }
        } else {
            check(false, "no se encontró el GameObject de la fixture")
        }

        if let textAsset = reference.objects.first(where: { $0.typeName == "TextAsset" }) {
            check(textAsset.name == "hola_mundo", "nombre del TextAsset = «\(textAsset.name)»")
            if let body = reference.originalBody(for: textAsset) {
                check(body.count > 350_000, "blob grande leído (\(body.count) B, cruza bloques de 128 KiB)")
            }
        }

        // Exportación en todos los modos
        print("\n[5] Exportación y verificación de integridad")
        let modes: [(String, CompressionType?)] = [
            ("none", CompressionType.none), ("lz4", CompressionType.lz4), ("lz4hc", CompressionType.lz4hc),
            ("lzma", CompressionType.lzma), ("original", nil)
        ]
        for (label, mode) in modes {
            do {
                let report = try BundleExporter.export(document: reference, compression: mode,
                                                       to: outputDirectory,
                                                       fileName: "lz4.bundle.\(label).bundle")
                check(report.verification.ok,
                      "export \(label): \(report.verification.summary)")
                print("        \(label.padding(toLength: 8, withPad: " ", startingAt: 0))"
                      + " \(report.originalSize) → \(report.exportedSize) B (\(report.differenceLabel))"
                      + " en \(String(format: "%.2f", report.duration)) s")
                if !report.verification.issues.isEmpty {
                    for issue in report.verification.issues.prefix(3) { print("        ! \(issue)") }
                }
            } catch {
                check(false, "export \(label): \(error.localizedDescription)")
            }
        }

        // Reapertura del bundle exportado en LZMA con un lector nuevo
        print("\n[6] Reapertura del bundle exportado")
        for (label, _) in modes {
            let url = outputDirectory.appendingPathComponent("lz4.bundle.\(label).bundle")
            do {
                let document = try AssetDocument.load(url: url, progress: { _ in })
                check(document.objects.count == reference.objects.count,
                      "\(label): \(document.objects.count) objetos releídos")
                let originalDump = dumpText(for: reference)
                let exportedDump = dumpText(for: document)
                check(originalDump == exportedDump && !originalDump.isEmpty,
                      "\(label): el volcado coincide con el original")
            } catch {
                check(false, "\(label): reapertura fallida — \(error.localizedDescription)")
            }
        }

        // Edición de un objeto
        print("\n[7] Edición de un objeto propio")
        await editTests(reference: reference, name: "lz4.bundle")

        // Bundles con varios nodos y contenedor antiguo
        print("\n[8] Contenedores adicionales")
        if let multiple = documents["multinode.bundle"] {
            check(multiple.containers.count == 2, "multinodo: \(multiple.containers.count) contenedores")
            do {
                let report = try BundleExporter.export(document: multiple, compression: .lzma,
                                                       to: outputDirectory, fileName: "multinode.export.bundle")
                check(report.verification.ok, "multinodo exportado en LZMA y verificado")
            } catch {
                check(false, "multinodo: \(error.localizedDescription)")
            }
        }
        if let legacy = documents["legacy.raw"] {
            check(legacy.bundle.isLegacy, "UnityRaw detectado como contenedor antiguo")
            do {
                let report = try BundleExporter.export(document: legacy, compression: .lz4,
                                                       to: outputDirectory, fileName: "legacy.export.bundle")
                check(report.verification.ok, "UnityRaw convertido a UnityFS y verificado")
                check(report.convertedFromLegacy, "el informe avisa de la conversión")
            } catch {
                check(false, "legacy: \(error.localizedDescription)")
            }
        }
    }

    static func dumpText(for document: AssetDocument) -> String {
        var lines: [String] = []
        for object in document.objects {
            guard let body = document.currentBody(for: object) else { continue }
            lines.append("\(object.containerPath)#\(object.pathID) \(object.typeName) \(object.byteSize)")
            lines.append(SHA256.hexDigest(body))
        }
        return lines.joined(separator: "\n")
    }

    /// Edita el GameObject, exporta, reabre y comprueba que el cambio persiste
    /// sin alterar el resto de objetos.
    static func editTests(reference: AssetDocument, name: String) async {
        guard let gameObject = reference.objects.first(where: { $0.typeName == "GameObject" }),
              let file = reference.file(for: gameObject),
              let entry = reference.entry(for: gameObject),
              let tree = file.type(for: entry)?.tree,
              let body = reference.originalBody(for: gameObject) else {
            check(false, "edición: no se pudo preparar el objeto")
            return
        }

        let outcome: (String?, Bool, Bool, Int) = await MainActor.run {
            do {
                let session = try ObjectEditSession(object: gameObject, tree: tree, body: body,
                                                    littleEndian: file.littleEndian)
                check(session.roundTripSafe,
                      "el objeto se reconstruye byte a byte desde su TypeTree")
                let json = session.text(format: .json)
                check(json.contains("\"m_Name\""), "el volcado JSON contiene los campos")

                // Importación de un volcado JSON: cambiar el nombre.
                var edited = json
                edited = edited.replacingOccurrences(of: "\"value\": \"Player\"",
                                                     with: "\"value\": \"Jugador_editado\"")
                let jsonReport = try session.apply(text: edited, format: .json)
                check(jsonReport.applied > 0,
                      "importación del volcado JSON aplicó \(jsonReport.applied) campo(s)")

                // Importación de un volcado TXT: cambiar un entero.
                let text = session.text(format: .text)
                let editedText = text.replacingOccurrences(of: "GameObject/m_Layer = 8",
                                                           with: "GameObject/m_Layer = 12")
                check(editedText != text, "el volcado TXT contiene el campo m_Layer")
                let txtReport = try session.apply(text: editedText, format: .text)
                check(txtReport.applied > 0,
                      "importación del volcado TXT aplicó \(txtReport.applied) campo(s)")
                check(session.isModified, "la sesión queda marcada como modificada")
                check(session.changes.contains { $0.newValue.contains("Jugador_editado") },
                      "el historial de cambios registra la edición")

                reference.setBody(session.currentBytes, for: gameObject)
                let export = try BundleExporter.export(document: reference, compression: .lzma,
                                                       to: outputDirectory,
                                                       fileName: "edited.lzma.bundle")
                check(export.verification.ok, "bundle editado exportado y verificado")
                return (nil, true, export.verification.ok, session.currentBytes.count)
            } catch {
                return (error.localizedDescription, false, false, 0)
            }
        }

        if let error = outcome.0 { check(false, "edición: \(error)") }
        check(outcome.1 && outcome.2, "flujo completo de edición + exportación")

        // Reapertura: el valor editado debe estar ahí y el resto intacto.
        let editedURL = outputDirectory.appendingPathComponent("edited.lzma.bundle")
        do {
            let document = try AssetDocument.load(url: editedURL, progress: { _ in })
            if let edited = document.objects.first(where: { $0.typeName == "GameObject" }),
               let file = document.file(for: edited),
               let entry = document.entry(for: edited),
               let tree = file.type(for: entry)?.tree,
               let body = document.originalBody(for: edited),
               let dump = try? TypeTreeCoding.readObject(tree: tree, data: body,
                                                         littleEndian: file.littleEndian).root {
                let flat = Dictionary(uniqueKeysWithValues: dump.flattened().map { ($0.path, $0.value?.displayText ?? "") })
                check(flat["GameObject/m_Name"] == "\"Jugador_editado\"",
                      "el nombre editado persiste tras exportar en LZMA")
                check(flat["GameObject/m_Layer"] == "12",
                      "m_Layer editado persiste (12)")
                check(flat["GameObject/m_Scale"] == "1.25",
                      "los campos no editados siguen intactos")
            } else {
                check(false, "no se pudo releer el objeto editado")
            }
            if let textAsset = document.objects.first(where: { $0.typeName == "TextAsset" }),
               let body = document.originalBody(for: textAsset) {
                check(body.count > 350_000, "el objeto grande sigue completo (\(body.count) B)")
            }
        } catch {
            check(false, "reapertura del bundle editado: \(error.localizedDescription)")
        }
    }

    // MARK: Archivos Unity reales

    /// Los bundles sintéticos no demuestran que el motor lea lo que Unity
    /// escribe de verdad. Estas fixtures se copiaron de un juego Unity
    /// 2022.3.22f1 (SerializedFile v22, metadata little-endian) y sus valores
    /// esperados salen de Tools/real_asset_oracle.py, un lector independiente.
    static func realFileTests() {
        print("\n[4] SerializedFile reales (v22)")

        let roots = [ProcessInfo.processInfo.environment["JVZX_REAL_DIR"],
                     "Tests/Fixtures/real",
                     workDirectory.appendingPathComponent("real").path].compactMap { $0 }
        guard let root = roots.map({ URL(fileURLWithPath: $0) })
                .first(where: { FileManager.default.fileExists(atPath: $0.appendingPathComponent("sharedassets0.assets").path) }) else {
            check(false, "faltan las fixtures reales (Tests/Fixtures/real)")
            return
        }

        let sharedURL = root.appendingPathComponent("sharedassets0.assets")
        let managersURL = root.appendingPathComponent("globalgamemanagers.assets")

        do {
            let document = try AssetDocument.load(url: sharedURL, progress: { _ in })
            check(document.bundle.isBareSerializedFile, "sharedassets0: se reconoce como SerializedFile suelto")
            check(document.files.first?.version == 22, "sharedassets0: versión 22")
            check(document.files.first?.unityVersion == "2022.3.22f1",
                  "sharedassets0: Unity 2022.3.22f1")
            check(document.files.first?.littleEndian == true,
                  "sharedassets0: metadata little-endian")
            check(document.objects.count == 23, "sharedassets0: 23 objetos (leídos \(document.objects.count))")
            check(document.totalObjectBytes == 376_169,
                  "sharedassets0: 376169 B de objetos (leídos \(document.totalObjectBytes))")
            let classes = Set(document.objects.map { $0.classID })
            check(classes == Set([150, 21, 43, 48, 90]),
                  "sharedassets0: tipos 150/21/43/48/90 (\(classes.sorted()))")
            check(document.objects.prefix(4).map { $0.byteSize } == [49, 908, 908, 268],
                  "sharedassets0: tamaños de los primeros objetos")

            // Ida y vuelta sin ediciones.
            let directory = outputDirectory.appendingPathComponent("real")
            let report = try BundleExporter.export(document: document, compression: nil,
                                                   to: directory, fileName: "sharedassets0.assets")
            check(report.verification.ok, "sharedassets0: la exportación se verifica (\(report.verification.issues.first ?? "sin problemas"))")
            check(report.exportedSize == report.originalSize,
                  "sharedassets0: mismo tamaño tras reexportar (\(report.exportedSize) B)")

            let reopened = try AssetDocument.load(url: report.url, progress: { _ in })
            check(reopened.objects.count == 23, "sharedassets0: sigue teniendo 23 objetos al reabrir")

            // Edición de un cuerpo conservando el tamaño: debe persistir.
            guard let first = document.objects.first,
                  let original = document.originalBody(for: first) else {
                check(false, "sharedassets0: no se pudo leer el primer objeto")
                return
            }
            var edited = original
            for index in edited.indices { edited[index] = 0xAB }
            document.setBody(edited, for: first)
            let editedReport = try BundleExporter.export(document: document, compression: nil,
                                                         to: directory, fileName: "sharedassets0-editado.assets")
            check(editedReport.verification.ok,
                  "sharedassets0: la edición se verifica (\(editedReport.verification.issues.first ?? "sin problemas"))")
            let editedDocument = try AssetDocument.load(url: editedReport.url, progress: { _ in })
            check(editedDocument.originalBody(for: first) == edited,
                  "sharedassets0: el cuerpo editado persiste byte a byte")
            check(editedDocument.objects.count == 23, "sharedassets0: la edición no pierde objetos")

            let managers = try AssetDocument.load(url: managersURL, progress: { _ in })
            check(managers.objects.count == 6, "globalgamemanagers: 6 objetos (leídos \(managers.objects.count))")
            check(managers.totalObjectBytes == 1_297,
                  "globalgamemanagers: 1297 B de objetos (leídos \(managers.totalObjectBytes))")

            // El mismo SerializedFile real dentro de un contenedor UnityFS.
            let wrappedURL = fixturesDirectory.appendingPathComponent("real_v22.bundle")
            if FileManager.default.fileExists(atPath: wrappedURL.path) {
                let wrapped = try AssetDocument.load(url: wrappedURL, progress: { _ in })
                check(wrapped.bundle.signature == "UnityFS" && wrapped.bundle.version == 7,
                      "real_v22.bundle: contenedor UnityFS v7")
                check(wrapped.files.first?.version == 22 && wrapped.files.first?.littleEndian == true,
                      "real_v22.bundle: SerializedFile v22 little-endian dentro del contenedor")
                check(wrapped.objects.count == 23 && wrapped.totalObjectBytes == 376_169,
                      "real_v22.bundle: 23 objetos / 376169 B")
            } else {
                check(false, "real_v22.bundle: falta la fixture combinada")
            }
        } catch {
            check(false, "archivos reales: \(error.localizedDescription)")
        }
    }
}
