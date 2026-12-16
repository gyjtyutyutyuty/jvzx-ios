"""
Genera fixtures de AssetBundle (UnityFS y UnityRaw) para el arnés de pruebas
del motor Swift. Usa el oráculo independiente (unityfs_ref) para el TypeTree y
añade escritura LZMA real con el módulo lzma de Python, de modo que el lector
Swift se valida contra archivos que no ha producido él mismo.
"""

import base64
import hashlib
import lzma
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from unityfs_ref import (TTNode, DumpNode, write_typetree, write_object,
                         lz4_compress)

OUT = "/tmp/jt/fixtures"


def tt(type_name, name, children=(), meta=0, byte_size=0, flags=1):
    node = TTNode(type_name, name, 0, byte_size, meta, flags)
    node.children = list(children)
    return node


def lzma_block(data: bytes) -> bytes:
    """Bloque LZMA de Unity: propiedades(5) + flujo LZMA1 crudo."""
    filters = [{"id": lzma.FILTER_LZMA1, "dict_size": 1 << 20, "lc": 3, "lp": 0, "pb": 2}]
    stream = lzma.compress(data, format=lzma.FORMAT_RAW, filters=filters)
    props = bytes([(2 * 5 + 0) * 9 + 3]) + struct.pack("<I", 1 << 20)
    return props + stream


def compress_block(data: bytes, mode: int) -> bytes:
    if mode == 0:
        return data
    if mode in (2, 3):
        return lz4_compress(data, hc=(mode == 3))
    if mode == 1:
        return lzma_block(data)
    raise ValueError(mode)


def write_unityfs(nodes, compression: int, unity="2021.3.15f1") -> bytes:
    blob = bytearray()
    entries = []
    for path, data in nodes:
        entries.append((path, len(blob), len(data)))
        blob += data

    blocks = []
    CHUNK = 0x20000
    for off in range(0, max(len(blob), 1), CHUNK):
        chunk = bytes(blob[off:off + CHUNK])
        packed = compress_block(chunk, compression)
        blocks.append((len(chunk), len(packed), compression, packed))

    directory = bytearray(b"\x11" * 16)
    directory += struct.pack(">i", len(blocks))
    for usize, csize, flags, _ in blocks:
        directory += struct.pack(">IIH", usize, csize, flags)
    directory += struct.pack(">i", len(entries))
    for path, offset, size in entries:
        directory += path.encode() + b"\x00"
        directory += struct.pack(">qqI", offset, size, 4)

    plain_dir = bytes(directory)
    packed_dir = compress_block(plain_dir, compression)

    header = bytearray(b"UnityFS\x00")
    header += struct.pack(">I", 7)
    header += unity.encode() + b"\x00"
    header += unity.encode() + b"\x00"
    total = len(header) + 8 + 4 + 4 + 4 + len(packed_dir) + sum(len(b[3]) for b in blocks)
    header += struct.pack(">q", total)
    header += struct.pack(">II", len(packed_dir), len(plain_dir))
    header += struct.pack(">I", compression)

    out = bytes(header) + packed_dir + b"".join(b[3] for b in blocks)
    assert len(out) == total, (len(out), total)
    return out


def write_unityraw(payload: bytes, unity="5.6.7f1") -> bytes:
    header = bytearray(b"UnityRaw\x00")
    header += struct.pack(">I", 0)
    header += unity.encode() + b"\x00"
    header += unity.encode() + b"\x00"
    header += b"\x00" * 64
    return bytes(header) + payload


# --------------------------------------------------------------------------
# Objetos de prueba
# --------------------------------------------------------------------------

def build_serialized():
    text_tree = tt("TextAsset", "TextAsset", [
        tt("string", "m_Name", meta=0x4000),
        tt("TypelessData", "m_Script"),
        tt("string", "m_PathName", meta=0x4000),
    ])

    vector_tree = tt("vector", "m_LocalPosition", [
        tt("float", "x"),
        tt("float", "y"),
        tt("float", "z"),
    ])

    transform_tree = tt("Transform", "Transform", [
        tt("string", "m_Name", meta=0x4000),
        vector_tree,
    ])

    component_tree = tt("GameObject", "GameObject", [
        tt("Array", "m_Component", [
            tt("int", "size"),
            tt("ComponentPair", "data", [
                tt("ComponentPair", "component", [
                    tt("SInt32", "m_FileID"),
                    tt("SInt64", "m_PathID"),
                ]),
            ]),
        ]),
        tt("SInt32", "m_Layer"),
        tt("string", "m_Name", meta=0x4000),
        tt("UInt16", "m_Tag"),
        tt("bool", "m_IsActive"),
        tt("UInt8", "m_Flags"),
        tt("double", "m_Scale"),
    ])

    blob = bytes(range(256)) * 1400          # ~350 KiB -> varios bloques de 128 KiB
    body_text = write_object(text_tree, DumpNode.from_json({
        "type": "TextAsset", "name": "TextAsset", "children": [
            {"type": "string", "name": "m_Name", "value": "hola_mundo"},
            {"type": "TypelessData", "name": "m_Script",
             "value": base64.b64encode(blob).decode()},
            {"type": "string", "name": "m_PathName", "value": "Assets/Text/uno.txt"},
        ]}))

    body_transform = write_object(transform_tree, DumpNode.from_json({
        "type": "Transform", "name": "Transform", "children": [
            {"type": "string", "name": "m_Name", "value": "Player"},
            {"type": "vector", "name": "m_LocalPosition", "children": [
                {"type": "float", "name": "x", "value": 1.5},
                {"type": "float", "name": "y", "value": -2.25},
                {"type": "float", "name": "z", "value": 0.0},
            ]},
        ]}))

    body_go = write_object(component_tree, DumpNode.from_json({
        "type": "GameObject", "name": "GameObject", "children": [
            {"type": "Array", "name": "m_Component", "value": 2, "children": [
                {"type": "ComponentPair", "name": "component", "children": [
                    {"type": "SInt32", "name": "m_FileID", "value": 0},
                    {"type": "SInt64", "name": "m_PathID", "value": 4}]},
                {"type": "ComponentPair", "name": "component", "children": [
                    {"type": "SInt32", "name": "m_FileID", "value": 0},
                    {"type": "SInt64", "name": "m_PathID", "value": 5}]},
            ]},
            {"type": "SInt32", "name": "m_Layer", "value": 8},
            {"type": "string", "name": "m_Name", "value": "Player"},
            {"type": "UInt16", "name": "m_Tag", "value": 0},
            {"type": "bool", "name": "m_IsActive", "value": True},
            {"type": "UInt8", "name": "m_Flags", "value": 200},
            {"type": "double", "name": "m_Scale", "value": 1.25},
        ]}))

    meta = bytearray(b"2021.3.15f1\x00")
    while len(meta) % 4:
        meta += b"\x00"
    meta += struct.pack(">i", 19)          # iPhone
    meta += b"\x01"                        # con TypeTree
    types = [(49, text_tree), (4, transform_tree), (1, component_tree)]
    meta += struct.pack(">i", len(types))
    for class_id, tree in types:
        meta += struct.pack(">i", class_id)
        meta += b"\x00"                    # is stripped
        meta += struct.pack(">h", -1)      # scriptTypeIndex (versión >= 17)
        meta += hashlib.sha1(b"jvzx").digest()[:16]
        meta += write_typetree(tree, len(meta))

    bodies = [(1, 0, body_text), (2, 1, body_transform), (4, 2, body_go)]
    meta += struct.pack(">i", len(bodies))
    data = bytearray()
    records = []
    for path_id, type_id, body in bodies:
        while len(data) % 8:
            data.append(0)
        records.append((path_id, len(data), len(body), type_id))
        data += body
    for path_id, offset, size, type_id in records:
        meta += struct.pack(">qIIi", path_id, offset, size, type_id)
    meta += struct.pack(">i", 0)   # scripts
    meta += struct.pack(">i", 0)   # externals
    meta += b"\x00"                # user info
    while len(meta) % 16:
        meta.append(0)
    data_offset = 16 + len(meta)
    total = data_offset + len(data)
    serialized = struct.pack(">IIII", len(meta), total, 21, data_offset) + bytes(meta) + bytes(data)
    return serialized


def main():
    os.makedirs(OUT, exist_ok=True)
    serialized = build_serialized()
    node = ("CAB-0123456789abcdef", serialized)

    variants = {
        "none.bundle": 0,
        "lz4.bundle": 2,
        "lz4hc.bundle": 3,
        "lzma.bundle": 1,
    }
    for name, mode in variants.items():
        blob = write_unityfs([node], mode)
        with open(os.path.join(OUT, name), "wb") as handle:
            handle.write(blob)
        print("%-14s %8d bytes (serialized %d)" % (name, len(blob), len(serialized)))

    raw = write_unityraw(serialized)
    with open(os.path.join(OUT, "legacy.raw"), "wb") as handle:
        handle.write(raw)
    print("%-14s %8d bytes" % ("legacy.raw", len(raw)))

    # Segundo nodo con un objeto extra, para comprobar bundles multi-nodo.
    twin = write_unityfs([node, ("CAB-fedcba9876543210", serialized)], 2)
    with open(os.path.join(OUT, "multinode.bundle"), "wb") as handle:
        handle.write(twin)
    print("%-14s %8d bytes" % ("multinode", len(twin)))

    # SerializedFile real de Unity 2022.3 (v22, little-endian) envuelto en un
    # contenedor UnityFS: valida el contenedor con metadata autentica.
    repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    real = os.path.join(repo, "Tests", "Fixtures", "real", "sharedassets0.assets")
    if os.path.exists(real):
        payload = open(real, "rb").read()
        blob = write_unityfs([("CAB-real-v22", payload)], 2)
        with open(os.path.join(OUT, "real_v22.bundle"), "wb") as handle:
            handle.write(blob)
        print("%-14s %8d bytes (serialized real %d)" % ("real_v22.bundle", len(blob), len(payload)))

    # Streams LZMA de referencia para validar el descompresor Swift.
    samples = {
        "empty": b"",
        "one": b"A",
        "text": (b"Unity AssetBundle JVZ X prueba de compresion. " * 400),
        "random": bytes((i * 37 + 11) & 0xFF for i in range(4096)),
        "zeros": b"\x00" * 200000,
    }
    stream_dir = "/tmp/jt/lzma"
    os.makedirs(stream_dir, exist_ok=True)
    for name, data in samples.items():
        with open(os.path.join(stream_dir, "plain_%s.bin" % name), "wb") as handle:
            handle.write(data)
        with open(os.path.join(stream_dir, "python_%s.bin" % name), "wb") as handle:
            handle.write(lzma_block(data))
    print("streams LZMA de referencia:", ", ".join(samples))


if __name__ == "__main__":
    main()
