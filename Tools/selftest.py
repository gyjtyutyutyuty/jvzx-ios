"""
SerializedFile (v21) read/patch/rebuild + fixture builder + self-test.

Run: python3 selftest.py
"""
import struct
import json
import hashlib
from unityfs_ref import (Reader, TTNode, read_typetree, write_typetree,
                         read_object, write_object, DumpNode,
                         read_bundle, write_bundle, lz4_compress, lz4_decompress,
                         COMPRESSION_NONE, COMPRESSION_LZ4, COMPRESSION_LZ4HC)


class ObjectEntry:
    def __init__(self):
        self.path_id = 0
        self.byte_start = 0
        self.byte_size = 0
        self.type_id = 0
        self.entry_offset = 0  # absolute offset of byte_start inside the file


class SType:
    def __init__(self):
        self.class_id = 0
        self.tree = None


class SerializedFile:
    def __init__(self):
        self.version = 21
        self.metadata_size = 0
        self.data_offset = 0
        self.unity_version = ""
        self.types = []
        self.objects = []
        self.raw = b""
        self.metadata = b""

    def object_bytes(self, obj):
        return self.raw[self.data_offset + obj.byte_start:
                         self.data_offset + obj.byte_start + obj.byte_size]


def read_serialized(data: bytes, little=False) -> SerializedFile:
    f = SerializedFile()
    f.raw = data
    r = Reader(data, 0, little)
    f.metadata_size = r.u32()
    r.u32()  # file size
    f.version = r.u32()
    f.data_offset = r.u32()
    if f.version >= 22:
        raise NotImplementedError("v22 header")
    meta_start = r.p
    f.metadata = data[meta_start:meta_start + f.metadata_size]
    f.unity_version = r.cstr()
    r.align(4)
    r.i32()  # target platform
    has_tree = r.u8() != 0
    type_count = r.i32()
    for _ in range(type_count):
        t = SType()
        t.class_id = r.i32()
        if f.version >= 16:
            r.u8()  # is stripped
        if f.version >= 17:
            r.read(2)  # scriptTypeIndex
        elif f.version >= 15 and t.class_id == 114:
            r.read(16)  # script id
        r.read(16)  # old type hash
        if has_tree:
            t.tree = read_typetree(r)
        f.types.append(t)
    count = r.i32()
    for _ in range(count):
        o = ObjectEntry()
        if f.version >= 22:
            r.align(4)
        o.path_id = r.i64()
        o.entry_offset = r.p
        o.byte_start = r.u32()
        o.byte_size = r.u32()
        o.type_id = r.i32()
        f.objects.append(o)
    return f


def rebuild_serialized(f: SerializedFile, new_bodies: dict, little=False) -> bytes:
    """new_bodies: pathID -> bytes. Rebuilds the data section and patches
    byte_start/byte_size in the untouched metadata buffer."""
    meta = bytearray(f.metadata)
    body = bytearray()
    entries = sorted(f.objects, key=lambda o: o.path_id)
    for o in entries:
        data = new_bodies.get(o.path_id, f.object_bytes(o))
        while len(body) % 8:
            body.append(0)
        off = len(body)
        body += data
        rel = o.entry_offset - 16
        struct.pack_into(">II", meta, rel, off, len(data))
    data_offset = 16 + len(meta)
    while data_offset % 16:
        data_offset += 1
    pad = data_offset - (16 + len(meta))
    total = data_offset + len(body)
    head = struct.pack(">IIII", len(meta), total, f.version, data_offset)
    return head + bytes(meta) + b"\x00" * pad + bytes(body)


# --------------------------------------------------------------------------
# fixture builder
# --------------------------------------------------------------------------

def _tt(type_name, name, children=(), meta=0, flags=1, byte_size=0):
    n = TTNode(type_name, name, 0, byte_size, meta, flags)
    n.children = list(children)
    return n


def build_fixture():
    text_tree = _tt("TextAsset", "TextAsset", [
        _tt("string", "m_Name", meta=0x8000),
        _tt("string", "m_Script", meta=0x8000),
        _tt("string", "m_PathName", meta=0x8000),
    ])
    comp_tree = _tt("GameObject", "GameObject", [
        _tt("Array", "m_Component", [
            _tt("SInt32", "size", meta=0x4000),
            _tt("vector", "data", [
                _tt("ComponentPair", "component", [
                    _tt("SInt32", "m_FileID"),
                    _tt("SInt64", "m_PathID"),
                ]),
            ]),
        ]),
        _tt("SInt32", "m_Layer"),
        _tt("string", "m_Name", meta=0x8000),
        _tt("UInt16", "m_Tag"),
        _tt("bool", "m_IsActive"),
    ])

    o0 = {
        "type": "TextAsset", "name": "TextAsset", "children": [
            {"type": "string", "name": "m_Name", "value": "hello_world"},
            {"type": "string", "name": "m_Script", "value": "print('hi')"},
            {"type": "string", "name": "m_PathName", "value": ""},
        ],
    }
    o1 = {
        "type": "GameObject", "name": "GameObject", "children": [
            {"type": "Array", "name": "m_Component", "value": 2, "children": [
                {"type": "ComponentPair", "name": "component", "children": [
                    {"type": "SInt32", "name": "m_FileID", "value": 0},
                    {"type": "SInt64", "name": "m_PathID", "value": 4},
                ]},
                {"type": "ComponentPair", "name": "component", "children": [
                    {"type": "SInt32", "name": "m_FileID", "value": 0},
                    {"type": "SInt64", "name": "m_PathID", "value": 5},
                ]},
            ]},
            {"type": "SInt32", "name": "m_Layer", "value": 0},
            {"type": "string", "name": "m_Name", "value": "Player"},
            {"type": "UInt16", "name": "m_Tag", "value": 0},
            {"type": "bool", "name": "m_IsActive", "value": 1},
        ],
    }

    bodies = [
        write_object(text_tree, DumpNode.from_json(o0)),
        write_object(comp_tree, DumpNode.from_json(o1)),
    ]

    # metadata
    m = bytearray()
    m += b"2021.3.15f1\x00"
    while len(m) % 4:
        m += b"\x00"
    m += struct.pack(">i", 19)      # target platform (iPhone)
    m += b"\x01"                     # enable type tree
    m += struct.pack(">i", 2)        # type count
    for class_id, tree in ((49, text_tree), (1, comp_tree)):
        m += struct.pack(">i", class_id)
        m += b"\x00"                 # is stripped
        m += struct.pack(">h", -1)   # scriptTypeIndex
        m += hashlib.sha1(b"x").digest()[:16]  # old type hash (16 bytes)
        m += write_typetree(tree, len(m))
    m += struct.pack(">i", 2)        # object count
    entries_start = len(m)
    body = bytearray()
    recs = []
    for i, (path_id, type_id, data) in enumerate(((1, 0, bodies[0]), (2, 1, bodies[1]))):
        while len(body) % 8:
            body.append(0)
        recs.append((path_id, len(body), len(data), type_id))
        body += data
    for path_id, off, size, type_id in recs:
        m += struct.pack(">qIIi", path_id, off, size, type_id)
    m += struct.pack(">i", 0)        # script count
    m += struct.pack(">i", 0)        # external count
    m += b"\x00"                     # user information
    while len(m) % 16:
        m += b"\x00"
    data_offset = 16 + len(m)
    total = data_offset + len(body)
    sf = struct.pack(">IIII", len(m), total, 21, data_offset) + bytes(m) + bytes(body)

    b = read_bundle(write_bundle(_wrap(sf), COMPRESSION_LZ4))
    return b, sf


def _wrap(sf_bytes):
    from unityfs_ref import Bundle, Node
    b = Bundle()
    b.version = 7
    b.unity_version = "2021.3.15f1"
    b.unity_revision = "2021.3.15f1"
    b.flags = 0
    n = Node()
    n.path = "CAB-0123456789abcdef"
    n.data = sf_bytes
    b.nodes = [n]
    return b


def run_selftest():
    ok = True

    def check(cond, msg):
        nonlocal ok
        print(("  PASS  " if cond else "  FAIL  ") + msg)
        if not cond:
            ok = False

    print("[1] LZ4 codec")
    import os
    for size in (0, 1, 4, 12, 13, 100, 4096, 131072):
        src = os.urandom(size)
        c = lz4_compress(src)
        check(lz4_decompress(c, size) == src, "roundtrip random size=%d" % size)
    rep = b"abcabcabcabc" * 500
    check(lz4_decompress(lz4_compress(rep), len(rep)) == rep, "roundtrip repetitive")
    check(lz4_decompress(lz4_compress(rep, hc=True), len(rep)) == rep, "roundtrip HC")
    try:
        import lz4.block as lb
        payload = os.urandom(5000) + b"AAAA" * 3000
        check(lb.decompress(lz4_compress(payload), uncompressed_size=len(payload)) == payload,
              "interop: ours -> lz4.block")
        check(lz4_decompress(lb.compress(payload, store_size=False), len(payload)) == payload,
              "interop: lz4.block -> ours")
    except ImportError:
        print("  SKIP  py-lz4 not installed (interop not checked)")

    print("[2] container + serialized")
    b, sf_original = build_fixture()
    check(len(b.nodes) == 1, "one node")
    sf = read_serialized(b.nodes[0].data)
    check(sf.unity_version == "2021.3.15f1", "unity version")
    check(len(sf.objects) == 2, "two objects")
    check([t.class_id for t in sf.types] == [49, 1], "class ids")

    print("[3] typetree dump fidelity")
    for o in sf.objects:
        tree = sf.types[o.type_id].tree
        raw = sf.object_bytes(o)
        dump = read_object(tree, raw)
        again = write_object(tree, dump)
        check(again == raw, "object %d byte-exact rebuild (%d bytes)" % (o.path_id, len(raw)))

    d0 = read_object(sf.types[0].tree, sf.object_bytes(sf.objects[0]))
    check(d0.children[0].value == "hello_world", "m_Name read")
    d1 = read_object(sf.types[1].tree, sf.object_bytes(sf.objects[1]))
    check(d1.children[0].value == 2, "array size read")
    check(len(d1.children[0].children) == 2, "array elements read")
    check(d1.children[2].value == "Player", "gameobject name")
    check(d1.children[3].value == 0, "u16 read")
    check(d1.children[4].value == 1, "bool read")

    print("[4] edit + rebuild + recompress")
    d0.children[0].value = "edited_name_longer"
    new_body = write_object(sf.types[0].tree, d0)
    sf2_bytes = rebuild_serialized(sf, {1: new_body})
    # rebuild a bundle around the new serialized file
    bundle = read_bundle(write_bundle(_wrap(sf2_bytes), COMPRESSION_LZ4))
    sf2 = read_serialized(bundle.nodes[0].data)
    d0b = read_object(sf2.types[0].tree, sf2.object_bytes(sf2.objects[0]))
    check(d0b.children[0].value == "edited_name_longer", "edited value persisted")
    d1b = read_object(sf2.types[1].tree, sf2.object_bytes(sf2.objects[1]))
    check(d1b.children[2].value == "Player", "untouched object intact")

    print("[5] export modes + integrity")
    for comp, label in ((COMPRESSION_NONE, "none"), (COMPRESSION_LZ4, "lz4"), (COMPRESSION_LZ4HC, "lz4hc")):
        out = write_bundle(_wrap(sf2_bytes), comp)
        rb = read_bundle(out)
        rsf = read_serialized(rb.nodes[0].data)
        dd = read_object(rsf.types[0].tree, rsf.object_bytes(rsf.objects[0]))
        check(dd.children[0].value == "edited_name_longer", "export %s -> reopen value" % label)
        check(rb.nodes[0].data == sf2_bytes, "export %s -> node bytes identical" % label)
        print("        %-5s size=%d (orig %d)" % (label, len(out), len(sf_original)))

    print("[6] dump json roundtrip")
    j = d0.to_json()
    check(DumpNode.from_json(json.loads(json.dumps(j))).to_json() == j, "json roundtrip")

    print()
    print("RESULT:", "ALL PASS" if ok else "FAILURES")
    return ok


def _reload(b2_src=None):
    return _wrap(b2_src)


if __name__ == "__main__":
    run_selftest()
