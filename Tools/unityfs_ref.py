"""
Reference implementation of the JVZ X asset engine core (Python).

Purpose: validate the algorithms that are ported 1:1 to Swift
(UnityFS container read/write, LZ4 block codec, SerializedFile metadata,
TypeTree-driven generic object dump + rebuild, recompression, integrity check).

It is NOT shipped as part of the app UI; it is the oracle used in the
self-test (selftest.py) so the Swift port is not written blind.
"""

import struct
import json
import hashlib
import base64

# --------------------------------------------------------------------------
# LZ4 block format (raw blocks, as used by Unity per-block)
# --------------------------------------------------------------------------

MINMATCH = 4
MFLIMIT = 12
LASTLITERALS = 5


def lz4_decompress(src: bytes, expected: int = None) -> bytes:
    dst = bytearray()
    i, n = 0, len(src)
    while i < n:
        token = src[i]
        i += 1
        ll = token >> 4
        if ll == 15:
            while True:
                b = src[i]
                i += 1
                ll += b
                if b != 255:
                    break
        if i + ll > n:
            raise ValueError("lz4: literal run past end")
        dst += src[i:i + ll]
        i += ll
        if i >= n:
            break
        if i + 2 > n:
            raise ValueError("lz4: truncated offset")
        off = src[i] | (src[i + 1] << 8)
        i += 2
        if off == 0 or off > len(dst):
            raise ValueError("lz4: invalid match offset")
        ml = token & 0x0F
        if ml == 15:
            while True:
                b = src[i]
                i += 1
                ml += b
                if b != 255:
                    break
        ml += MINMATCH
        start = len(dst) - off
        for k in range(ml):
            dst.append(dst[start + k])
    if expected is not None and len(dst) != expected:
        raise ValueError("lz4: size mismatch %d != %d" % (len(dst), expected))
    return bytes(dst)


def lz4_compress(src: bytes, hc: bool = False) -> bytes:
    n = len(src)
    dst = bytearray()
    if n == 0:
        return b"\x00"
    table = {}
    chain = {} if hc else None
    anchor = 0
    i = 0
    limit = n - MFLIMIT
    if limit < 0:
        limit = 0
    while i <= limit:
        key = src[i:i + 4]
        cand = table.get(key)
        table[key] = i
        if hc:
            hist = chain.setdefault(key, [])
            best = None
            best_len = 0
            maxl = min(len(src) - i, n - LASTLITERALS - i)
            for c in reversed(hist[-32:]):
                l = 0
                while l < maxl and src[c + l] == src[i + l]:
                    l += 1
                if l > best_len:
                    best_len = l
                    best = c
            if best is not None and best_len >= 4:
                cand = best
            else:
                cand = None
            hist.append(i)
            if len(hist) > 64:
                hist.pop(0)
        if cand is None or i - cand > 65535:
            i += 1
            continue
        mlen = 4
        maxlen = n - LASTLITERALS - i
        while mlen < maxlen and src[cand + mlen] == src[i + mlen]:
            mlen += 1
        lit = src[anchor:i]
        ll = len(lit)
        ml = mlen - MINMATCH
        token_pos = len(dst)
        dst.append(0)
        tok = 0
        if ll >= 15:
            tok |= 0xF0
            rem = ll - 15
            while rem >= 255:
                dst.append(255)
                rem -= 255
            dst.append(rem)
        else:
            tok |= (ll << 4)
        dst += lit
        dst.append((i - cand) & 0xFF)
        dst.append(((i - cand) >> 8) & 0xFF)
        if ml >= 15:
            tok |= 0x0F
            rem = ml - 15
            while rem >= 255:
                dst.append(255)
                rem -= 255
            dst.append(rem)
        else:
            tok |= ml
        dst[token_pos] = tok
        i += mlen
        anchor = i
    lit = src[anchor:]
    ll = len(lit)
    token_pos = len(dst)
    dst.append(0)
    if ll >= 15:
        dst[token_pos] = 0xF0
        rem = ll - 15
        while rem >= 255:
            dst.append(255)
            rem -= 255
        dst.append(rem)
    else:
        dst[token_pos] = ll << 4
    dst += lit
    return bytes(dst)


# --------------------------------------------------------------------------
# Binary helpers (big endian, like Unity)
# --------------------------------------------------------------------------

class Reader:
    def __init__(self, data, pos=0, little=False):
        self.d = data
        self.p = pos
        self.little = little

    def e(self):
        return "<" if self.little else ">"

    def read(self, n):
        if self.p + n > len(self.d):
            raise ValueError("read past end (%d+%d>%d)" % (self.p, n, len(self.d)))
        v = self.d[self.p:self.p + n]
        self.p += n
        return v

    def u8(self):
        return self.read(1)[0]

    def u16(self):
        return struct.unpack(self.e() + "H", self.read(2))[0]

    def i32(self):
        return struct.unpack(self.e() + "i", self.read(4))[0]

    def u32(self):
        return struct.unpack(self.e() + "I", self.read(4))[0]

    def i64(self):
        return struct.unpack(self.e() + "q", self.read(8))[0]

    def f32(self):
        return struct.unpack(self.e() + "f", self.read(4))[0]

    def f64(self):
        return struct.unpack(self.e() + "d", self.read(8))[0]

    def cstr(self):
        start = self.p
        while self.p < len(self.d) and self.d[self.p] != 0:
            self.p += 1
        s = self.d[start:self.p].decode("utf-8", "replace")
        self.p += 1
        return s

    def align(self, n=4):
        rem = self.p % n
        if rem:
            self.p += n - rem


# --------------------------------------------------------------------------
# UnityFS container
# --------------------------------------------------------------------------

FLAG_COMPRESSION_MASK = 0x3F
COMPRESSION_NONE = 0
COMPRESSION_LZMA = 1
COMPRESSION_LZ4 = 2
COMPRESSION_LZ4HC = 3


class BlockInfo:
    def __init__(self):
        self.uncompressed = 0
        self.compressed = 0
        self.flags = 0


class Node:
    def __init__(self):
        self.path = ""
        self.offset = 0
        self.size = 0
        self.flags = 0
        self.data = b""


class Bundle:
    def __init__(self):
        self.signature = "UnityFS"
        self.version = 7
        self.unity_version = ""
        self.unity_revision = ""
        self.file_size = 0
        self.blocks_info_size = 0
        self.blocks_info_uncompressed = 0
        self.flags = 0
        self.blocks = []
        self.nodes = []


def _decompress_blocks_info(payload, comp, uncompressed_size):
    if comp == COMPRESSION_NONE:
        return payload
    if comp in (COMPRESSION_LZ4, COMPRESSION_LZ4HC):
        return lz4_decompress(payload, uncompressed_size)
    if comp == COMPRESSION_LZMA:
        # props(5) + le64 size == .lzma alone header
        raise NotImplementedError("LZMA handled by SWCompression in Swift")
    raise ValueError("unknown compression %d" % comp)


def read_bundle(data: bytes) -> Bundle:
    r = Reader(data)
    b = Bundle()
    b.signature = r.cstr()
    if b.signature not in ("UnityFS", "UnityRaw", "UnityWeb", "UnityArchive"):
        raise ValueError("not a unity bundle: %r" % b.signature)
    if b.signature == "UnityFS":
        b.version = r.u32()
        b.unity_version = r.cstr()
        b.unity_revision = r.cstr()
        b.file_size = r.i64()
        b.blocks_info_size = r.u32()
        b.blocks_info_uncompressed = r.u32()
        b.flags = r.u32()
        comp = b.flags & FLAG_COMPRESSION_MASK
        info_at_end = (b.flags & 0x80) != 0
        if info_at_end:
            pos = len(data) - b.blocks_info_size
        else:
            pos = r.p
        payload = data[pos:pos + b.blocks_info_size]
        info = _decompress_blocks_info(payload, comp, b.blocks_info_uncompressed)
        br = Reader(info)
        if b.version >= 7:
            br.read(16)  # hash
        block_count = br.u32()
        for _ in range(block_count):
            blk = BlockInfo()
            blk.uncompressed = br.u32()
            blk.compressed = br.u32()
            blk.flags = br.u16() if b.version >= 7 else comp
            b.blocks.append(blk)
        node_count = br.u32()
        for _ in range(node_count):
            nd = Node()
            nd.path = br.cstr()
            if b.version >= 7:
                nd.offset = br.i64()
                nd.size = br.i64()
            else:
                nd.offset = br.u32()
                nd.size = br.u32()
            nd.flags = br.u32()
            b.nodes.append(nd)
        # decompress blocks
        blob = bytearray()
        p = pos + b.blocks_info_size
        for blk in b.blocks:
            raw = data[p:p + blk.compressed]
            p += blk.compressed
            if blk.flags == COMPRESSION_NONE:
                blob += raw
            elif blk.flags in (COMPRESSION_LZ4, COMPRESSION_LZ4HC):
                blob += lz4_decompress(raw, blk.uncompressed)
            else:
                raise NotImplementedError("block LZMA")
        for nd in b.nodes:
            nd.data = bytes(blob[nd.offset:nd.offset + nd.size])
    else:
        # UnityRaw / UnityWeb: legacy, single file, optional header only
        b.version = r.u32()
        b.unity_version = r.cstr()
        b.unity_revision = r.cstr()
        size = r.i32()
        if b.signature == "UnityWeb":
            r.i32()  # uncompressed size
        b.nodes.append(Node())
        b.nodes[0].path = "mainData"
        b.nodes[0].size = size
        b.nodes[0].data = data[r.p:r.p + size]
    return b


def write_bundle(b: Bundle, compression: int) -> bytes:
    # rebuild the uncompressed blob from node data
    blob = bytearray()
    for nd in b.nodes:
        nd.offset = len(blob)
        nd.size = len(nd.data)
        blob += nd.data
    # chunk into 128 KiB blocks
    b.blocks = []
    CHUNK = 0x20000
    for off in range(0, max(len(blob), 1), CHUNK):
        chunk = bytes(blob[off:off + CHUNK])
        blk = BlockInfo()
        blk.uncompressed = len(chunk)
        if compression == COMPRESSION_NONE:
            packed = chunk
        elif compression in (COMPRESSION_LZ4, COMPRESSION_LZ4HC):
            packed = lz4_compress(chunk, hc=(compression == COMPRESSION_LZ4HC))
        else:
            raise NotImplementedError("LZMA compression not supported")
        blk.flags = compression
        blk.compressed = len(packed)
        blk.data = packed
        b.blocks.append(blk)
    # blocks info
    bi = bytearray()
    if b.version >= 7:
        bi += b"\x00" * 16
    bi += struct.pack(">I", len(b.blocks))
    for blk in b.blocks:
        bi += struct.pack(">II", blk.uncompressed, blk.compressed)
        if b.version >= 7:
            bi += struct.pack(">H", blk.flags)
    bi += struct.pack(">I", len(b.nodes))
    for nd in b.nodes:
        bi += nd.path.encode("utf-8") + b"\x00"
        if b.version >= 7:
            bi += struct.pack(">qq", nd.offset, nd.size)
        else:
            bi += struct.pack(">II", nd.offset, nd.size)
        bi += struct.pack(">I", nd.flags)
    bi = bytes(bi)
    if compression == COMPRESSION_NONE:
        bi_packed = bi
    else:
        bi_packed = lz4_compress(bi, hc=(compression == COMPRESSION_LZ4HC))
    header = bytearray()
    header += b.signature.encode() + b"\x00"
    header += struct.pack(">I", b.version)
    header += b.unity_version.encode() + b"\x00"
    header += b.unity_revision.encode() + b"\x00"
    body = bytes(bi_packed) + b"".join(blk.data for blk in b.blocks)
    total = len(header) + 8 + len(body)
    header += struct.pack(">q", total)
    header += struct.pack(">II", len(bi_packed), len(bi))
    header += struct.pack(">I", (b.flags & 0xFFFFFFC0) | compression)
    return bytes(header) + body


# --------------------------------------------------------------------------
# TypeTree
# --------------------------------------------------------------------------

PRIMITIVES = {
    "SInt8": ("b", 1), "UInt8": ("B", 1), "char": ("B", 1), "bool": ("?", 1),
    "SInt16": ("h", 2), "short": ("h", 2), "UInt16": ("H", 2), "unsigned short": ("H", 2),
    "SInt32": ("i", 4), "int": ("i", 4), "UInt32": ("I", 4), "unsigned int": ("I", 4),
    "SInt64": ("q", 8), "long long": ("q", 8), "UInt64": ("Q", 8),
    "unsigned long long": ("Q", 8), "float": ("f", 4), "double": ("d", 8),
}


class TTNode:
    def __init__(self, type_name="", name="", level=0, byte_size=0, meta=0, flags=0):
        self.type = type_name
        self.name = name
        self.level = level
        self.byte_size = byte_size
        self.meta = meta
        self.flags = flags
        self.children = []


def read_typetree(r: Reader) -> TTNode:
    node_count = r.i32()
    str_size = r.i32()
    raw = []
    for _ in range(node_count):
        version = r.u16()
        level = r.u8()
        tflags = r.u8()
        toff = r.u32()
        noff = r.u32()
        bsize = r.i32()
        index = r.i32()
        meta = r.i32()
        raw.append((version, level, tflags, toff, noff, bsize, index, meta))
    buf = r.read(str_size)

    def get(off):
        off &= 0x7FFFFFFF
        if off >= len(buf):
            return ""
        end = buf.find(b"\x00", off)
        if end < 0:
            end = len(buf)
        return buf[off:end].decode("utf-8", "replace")

    root = None
    stack = []
    for (version, level, tflags, toff, noff, bsize, index, meta) in raw:
        node = TTNode(get(toff), get(noff), level, bsize, meta, tflags)
        while stack and stack[-1].level >= level:
            stack.pop()
        if stack:
            stack[-1].children.append(node)
        else:
            root = node
        stack.append(node)
    return root


def write_typetree(root: TTNode, start: int = 0) -> bytes:
    flat = []

    def walk(n, level):
        flat.append((n, level))
        for c in n.children:
            walk(c, level + 1)

    walk(root, 0)
    strs = bytearray()
    offsets = {}

    def sid(s):
        if s not in offsets:
            offsets[s] = len(strs)
            strs.extend(s.encode() + b"\x00")
        return offsets[s]

    body = bytearray()
    for n, level in flat:
        body += struct.pack(">HBBIIIii", 1, level, n.flags, sid(n.type), sid(n.name),
                            n.byte_size, 0, n.meta)
    # Unity alinea el flujo de metadata a 4 bytes DESPUES del buffer de
    # cadenas; el relleno depende de la posicion absoluta, no del arbol.
    pad = (4 - ((start + 8 + len(body) + len(strs)) % 4)) % 4
    strs += b"\x00" * pad
    out = bytearray()
    out += struct.pack(">ii", len(flat), len(strs))
    out += body + bytes(strs)
    return bytes(out)


# --------------------------------------------------------------------------
# Generic TypeTree-driven reader / writer
# --------------------------------------------------------------------------

class DumpNode:
    def __init__(self, type_name="", name=""):
        self.type = type_name
        self.name = name
        self.value = None
        self.children = []

    def to_json(self):
        o = {"type": self.type, "name": self.name}
        if self.children:
            o["children"] = [c.to_json() for c in self.children]
        else:
            o["value"] = self.value
        return o

    @staticmethod
    def from_json(o):
        n = DumpNode(o.get("type", ""), o.get("name", ""))
        if "children" in o:
            n.children = [DumpNode.from_json(c) for c in o["children"]]
        else:
            n.value = o.get("value")
        return n


def _is_array(tt: TTNode):
    return tt.type == "Array" or (tt.type == "vector" and tt.children)


def read_object(tt_root: TTNode, data: bytes, endian_little=False) -> DumpNode:
    r = Reader(data, 0, endian_little)

    def read_node(tt: TTNode, name: str) -> DumpNode:
        dn = DumpNode(tt.type, name or tt.name)
        t = tt.type
        if t in PRIMITIVES:
            fmt, size = PRIMITIVES[t]
            dn.value = struct.unpack(r.e() + fmt, r.read(size))[0]
            if isinstance(dn.value, bytes):
                dn.value = base64.b64encode(dn.value).decode()
        elif t == "string":
            dn.value = r.cstr()
            r.align(4)
        elif t == "TypelessData":
            n = r.i32()
            dn.value = base64.b64encode(r.read(n)).decode()
        elif t == "Array":
            size_child = next(c for c in tt.children if c.name == "size")
            data_child = next(c for c in tt.children if c.name == "data")
            count_r = Reader(data, r.p, endian_little)
            count = count_r.i32()
            r.p += 4
            dn.value = count
            elem = data_child.children[0] if data_child.children else None
            for i in range(count):
                if elem is None:
                    break
                dn.children.append(read_node(elem, "[%d]" % i))
                if elem.meta & 0x4000:
                    r.align(4)
        elif t == "vector":
            elem = tt.children[0] if tt.children else None
            i = 0
            while r.p < len(data) and elem is not None:
                dn.children.append(read_node(elem, "[%d]" % i))
                i += 1
                if elem.meta & 0x4000:
                    r.align(4)
        else:
            for c in tt.children:
                dn.children.append(read_node(c, c.name))
        if tt.meta & 0x4000:
            r.align(4)
        return dn

    root = read_node(tt_root, tt_root.name)
    root.consumed = r.p
    return root


def write_object(tt_root: TTNode, dump: DumpNode, little=False) -> bytes:
    out = bytearray()

    def w(fmt, v):
        out.extend(struct.pack(("<" if little else ">") + fmt, v))

    def align():
        rem = len(out) % 4
        if rem:
            out.extend(b"\x00" * (4 - rem))

    def write_node(tt: TTNode, dn: DumpNode):
        t = tt.type
        if t in PRIMITIVES:
            fmt, size = PRIMITIVES[t]
            v = dn.value
            if t == "bool":
                v = bool(v)
            elif fmt in ("f", "d"):
                v = float(v)
            else:
                v = int(v)
            w(fmt, v)
        elif t == "string":
            s = dn.value or ""
            out.extend(s.encode("utf-8") + b"\x00")
            align()
        elif t == "TypelessData":
            blob = base64.b64decode(dn.value or "")
            w("i", len(blob))
            out.extend(blob)
        elif t == "Array":
            data_child = next(c for c in tt.children if c.name == "data")
            elem = data_child.children[0] if data_child.children else None
            w("i", len(dn.children))
            for c in dn.children:
                write_node(elem, c)
                if elem.meta & 0x4000:
                    align()
        elif t == "vector":
            elem = tt.children[0] if tt.children else None
            for c in dn.children:
                write_node(elem, c)
                if elem.meta & 0x4000:
                    align()
        else:
            for i, ctt in enumerate(tt.children):
                child = dn.children[i] if i < len(dn.children) else DumpNode(ctt.type, ctt.name)
                write_node(ctt, child)
        if tt.meta & 0x4000:
            align()

    write_node(tt_root, dump)
    return bytes(out)
