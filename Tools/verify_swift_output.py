"""
Validación cruzada: lee con el oráculo Python los bundles que ha exportado el
motor Swift y comprueba valores y bytes. Incluye LZMA, que el oráculo no
soporta de serie (se añade aquí con el módulo lzma estándar).
"""

import base64
import lzma
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import unityfs_ref as U

OUT = "/tmp/jt/out"
FIXTURES = "/tmp/jt/fixtures"


def lzma_decompress(payload: bytes) -> bytes:
    props = payload[0]
    lc = props % 9
    rest = props // 9
    lp = rest % 5
    pb = rest // 5
    dictionary = struct.unpack("<I", payload[1:5])[0]
    filters = [{"id": lzma.FILTER_LZMA1, "dict_size": max(dictionary, 4096),
                "lc": lc, "lp": lp, "pb": pb}]
    return lzma.decompress(payload[5:], format=lzma.FORMAT_RAW, filters=filters)


def read_bundle_any(data: bytes):
    """Lector UnityFS con soporte LZMA (el oráculo no lo trae)."""
    r = U.Reader(data)
    bundle = U.Bundle()
    bundle.signature = r.cstr()
    if bundle.signature != "UnityFS":
        return U.read_bundle(data)
    bundle.version = r.u32()
    bundle.unity_version = r.cstr()
    bundle.unity_revision = r.cstr()
    bundle.file_size = r.i64()
    bundle.blocks_info_size = r.u32()
    bundle.blocks_info_uncompressed = r.u32()
    bundle.flags = r.u32()
    comp = bundle.flags & U.FLAG_COMPRESSION_MASK
    position = len(data) - bundle.blocks_info_size if (bundle.flags & 0x80) else r.p
    payload = data[position:position + bundle.blocks_info_size]
    info = decompress_any(payload, comp, bundle.blocks_info_uncompressed)
    br = U.Reader(info)
    if bundle.version >= 7:
        br.read(16)
    for _ in range(br.u32()):
        block = U.BlockInfo()
        block.uncompressed = br.u32()
        block.compressed = br.u32()
        block.flags = br.u16() if bundle.version >= 7 else comp
        bundle.blocks.append(block)
    for _ in range(br.u32()):
        node = U.Node()
        node.path = br.cstr()
        node.offset = br.i64() if bundle.version >= 7 else br.u32()
        node.size = br.i64() if bundle.version >= 7 else br.u32()
        node.flags = br.u32()
        bundle.nodes.append(node)
    blob = bytearray()
    cursor = position + bundle.blocks_info_size
    for block in bundle.blocks:
        raw = data[cursor:cursor + block.compressed]
        cursor += block.compressed
        blob += decompress_any(raw, block.flags, block.uncompressed)
    for node in bundle.nodes:
        node.data = bytes(blob[node.offset:node.offset + node.size])
    return bundle


def decompress_any(payload, comp, expected):
    if comp == U.COMPRESSION_NONE:
        return payload
    if comp in (U.COMPRESSION_LZ4, U.COMPRESSION_LZ4HC):
        return U.lz4_decompress(payload, expected)
    if comp == U.COMPRESSION_LZMA:
        return lzma_decompress(payload)
    raise ValueError("compresión desconocida %d" % comp)


failures = 0
checks = 0


def check(condition, message):
    global failures, checks
    checks += 1
    print(("  PASS  " if condition else "  FAIL  ") + message)
    if not condition:
        failures += 1


def read_objects(path):
    data = open(path, "rb").read()
    bundle = read_bundle_any(data)
    result = []
    for node in bundle.nodes:
        sf = U.read_serialized(node.data) if hasattr(U, "read_serialized") else None
        result.append((node, sf))
    return bundle, result


def main():
    from selftest import read_serialized

    print("Validación cruzada Python ← Swift")
    reference = open(os.path.join(FIXTURES, "lz4.bundle"), "rb").read()
    reference_bundle = read_bundle_any(reference)
    reference_node = reference_bundle.nodes[0].data

    modes = ["none", "lz4", "lz4hc", "lzma", "original"]
    for mode in modes:
        path = os.path.join(OUT, "lz4.bundle.%s.bundle" % mode)
        if not os.path.exists(path):
            check(False, "%s: no existe el archivo exportado" % mode)
            continue
        try:
            raw = open(path, "rb").read()
            bundle = read_bundle_any(raw)
            check(len(bundle.nodes) == 1, "%s: un nodo tras releer" % mode)
            node = bundle.nodes[0]
            check(node.data == reference_node,
                  "%s: el nodo coincide byte a byte con el original" % mode)
            sf = read_serialized(node.data)
            check(len(sf.objects) == 3, "%s: %d objetos" % (mode, len(sf.objects)))
            dumps = {}
            for obj in sf.objects:
                tree = sf.types[obj.type_id].tree
                dumps[obj.path_id] = U.read_object(tree, sf.object_bytes(obj))
            check(len(dumps) == 3, "%s: tres volcados legibles" % mode)
        except Exception as error:                              # noqa: BLE001
            check(False, "%s: %s" % (mode, error))
        print("        %-8s %d bytes" % (mode, os.path.getsize(path)))

    print("\nBundle editado (exportado por Swift en LZMA)")
    path = os.path.join(OUT, "edited.lzma.bundle")
    try:
        raw = open(path, "rb").read()
        bundle = read_bundle_any(raw)
        sf = read_serialized(bundle.nodes[0].data)
        game = next(o for o in sf.objects if o.path_id == 4)
        dump = U.read_object(sf.types[game.type_id].tree, sf.object_bytes(game))
        values = {child.name: child.value for child in dump.children}
        check(values.get("m_Name") == "Jugador_editado",
              "el nombre editado llega intacto: %r" % values.get("m_Name"))
        check(values.get("m_Layer") == 12, "m_Layer = %r" % values.get("m_Layer"))
        check(values.get("m_Scale") == 1.25, "m_Scale intacto: %r" % values.get("m_Scale"))
        check(values.get("m_IsActive") is True, "m_IsActive intacto")
        text = next(o for o in sf.objects if o.path_id == 1)
        body = sf.object_bytes(text)
        check(len(body) > 350000, "el objeto grande sigue completo (%d B)" % len(body))
        print("        edited.lzma.bundle %d bytes" % len(raw))
    except Exception as error:                                  # noqa: BLE001
        check(False, "bundle editado: %s" % error)

    print("\nMultinodo y contenedor antiguo convertido")
    for name, expected_objects in (("multinode.export.bundle", 6), ("legacy.export.bundle", 3)):
        path = os.path.join(OUT, name)
        try:
            bundle = read_bundle_any(open(path, "rb").read())
            total = 0
            for node in bundle.nodes:
                total += len(read_serialized(node.data).objects)
            check(total == expected_objects,
                  "%s: %d objetos en %d nodo(s)" % (name, total, len(bundle.nodes)))
        except Exception as error:                              # noqa: BLE001
            check(False, "%s: %s" % (name, error))

    print("\nFlujos LZMA producidos por Swift, leídos con el módulo lzma")
    for name in ("empty", "one", "text", "random", "zeros"):
        path = os.path.join(OUT, "swift_%s.bin" % name)
        plain = open("/tmp/jt/lzma/plain_%s.bin" % name, "rb").read()
        try:
            data = open(path, "rb").read()
            out = lzma_decompress(data)
            check(out == plain, "%s: %d B → %d B, contenido idéntico" % (name, len(plain), len(data)))
        except Exception as error:                              # noqa: BLE001
            check(False, "%s: %s" % (name, error))

    print("")
    print("RESULTADO: %d/%d comprobaciones correctas" % (checks - failures, checks))
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
