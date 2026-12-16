#!/usr/bin/env python3
"""Lector de referencia de SerializedFile (independiente del codigo Swift).

Se usa para obtener la verdad de campo sobre archivos Unity reales: cabecera
clasica (v<22) y extendida (v>=22), tabla de tipos y tabla de objetos. La
salida es JSON estable para comparar contra el motor Swift.

Uso:
    python3 Tools/real_asset_oracle.py archivo.assets [mas archivos...]
"""

import json
import struct
import sys


class Reader:
    def __init__(self, data, endian=">"):
        self.data = data
        self.offset = 0
        self.endian = endian

    def set_endian(self, endian):
        self.endian = endian

    def take(self, count):
        if self.offset + count > len(self.data):
            raise ValueError("lectura fuera del archivo")
        chunk = self.data[self.offset:self.offset + count]
        self.offset += count
        return chunk

    def u8(self):
        return self.take(1)[0]

    def u16(self):
        return struct.unpack(self.endian + "H", self.take(2))[0]

    def i16(self):
        return struct.unpack(self.endian + "h", self.take(2))[0]

    def u32(self):
        return struct.unpack(self.endian + "I", self.take(4))[0]

    def i32(self):
        return struct.unpack(self.endian + "i", self.take(4))[0]

    def u64(self):
        return struct.unpack(self.endian + "Q", self.take(8))[0]

    def i64(self):
        return struct.unpack(self.endian + "q", self.take(8))[0]

    def cstring(self):
        start = self.offset
        while self.offset < len(self.data) and self.data[self.offset] != 0:
            self.offset += 1
        text = self.data[start:self.offset].decode("utf-8", "replace")
        self.offset += 1
        return text

    def align(self, size):
        self.offset = (self.offset + size - 1) // size * size


def read_header(data):
    """La cabecera de SerializedFile siempre va en big-endian."""
    head = Reader(data, ">")
    header = {}
    header["metadata_size_legacy"] = head.u32()
    header["file_size_legacy"] = head.u32()
    header["version"] = head.u32()
    header["data_offset_legacy"] = head.u32()
    if header["version"] >= 22:
        head.offset = 16
        header["metadata_size"] = head.u64()
        header["file_size"] = head.u64()
        header["data_offset"] = head.u64()
        header["endian_flag"] = head.u64()
        header["metadata_start"] = 48
        # 0 = little endian, 1 = big endian (comprobado sobre archivos 2022.3)
        header["little_endian"] = header["endian_flag"] == 0
    else:
        header["metadata_size"] = header["metadata_size_legacy"]
        header["file_size"] = header["file_size_legacy"]
        header["data_offset"] = header["data_offset_legacy"]
        header["endian_flag"] = 1
        header["metadata_start"] = 16
        header["little_endian"] = False
    return header


def read_typetree(reader):
    nodes = []
    level = 0
    string_buffer_size = reader.i32()
    node_count = reader.i32()
    if node_count < 0 or node_count > 100000:
        raise ValueError("type tree con %d nodos" % node_count)
    node_size = reader.u8()
    if node_size < 24 or node_size > 32:
        raise ValueError("nodo de type tree de %d bytes" % node_size)
    for _ in range(node_count):
        node = {}
        node["version"] = reader.u16()
        node["level"] = reader.u8()
        node["flags"] = reader.u8()
        node["type_str_offset"] = reader.u32()
        node["name_str_offset"] = reader.u32()
        node["byte_size"] = reader.i32()
        node["index"] = reader.i32()
        node["meta_flag"] = reader.i32()
        if node["version"] >= 19:
            node["ref_type_hash"] = reader.u64()
        nodes.append(node)
    if string_buffer_size > 0:
        raw = reader.take(string_buffer_size)
        reader.align(4)
        strings = raw.decode("utf-8", "replace")
        for node in nodes:
            node["type"] = read_string(strings, node["type_str_offset"])
            node["name"] = read_string(strings, node["name_str_offset"])
        # El nivel 0 cierra el arbol; el nombre del tipo es el del nodo raiz.
        level = 0
        for node in nodes:
            if node["level"] == 0 and level == 0:
                level = 1
    return nodes


def read_string(buffer, offset):
    if offset <= 0 or offset >= len(buffer):
        return ""
    end = buffer.find("\0", offset)
    if end < 0:
        end = len(buffer)
    return buffer[offset:end]


CLASS_NAMES = {
    1: "GameObject", 4: "Transform", 21: "Material", 23: "MeshRenderer",
    28: "Texture2D", 33: "MeshFilter", 43: "Mesh", 48: "Shader",
    49: "TextAsset", 74: "AnimationClip", 83: "AudioClip", 114: "MonoBehaviour",
    128: "Font", 213: "Sprite", 222: "CanvasRenderer", 223: "Canvas",
    224: "RectTransform", 225: "CanvasGroup",
}


def parse(path):
    data = open(path, "rb").read()
    header = read_header(data)
    meta = Reader(data[header["metadata_start"]:
                      header["metadata_start"] + header["metadata_size"]],
                  "<" if header["little_endian"] else ">")
    result = {
        "path": path,
        "size": len(data),
        "version": header["version"],
        "metadata_size": header["metadata_size"],
        "data_offset": header["data_offset"],
        "little_endian": header["little_endian"],
        "unity_version": meta.cstring(),
        "target_platform": meta.i32(),
        "has_type_tree": meta.u8() != 0,
    }
    type_count = meta.i32()
    result["type_count"] = type_count
    types = []
    for _ in range(type_count):
        entry = {"class_id": meta.i32()}
        if header["version"] >= 16:
            entry["stripped"] = meta.u8() != 0
        if header["version"] >= 17:
            entry["script_type_index"] = meta.i16()
        elif header["version"] >= 15 and entry["class_id"] == 114:
            meta.take(16)
        meta.take(16)  # hash
        if result["has_type_tree"]:
            tree = read_typetree(meta)
            entry["tree_nodes"] = len(tree)
            entry["tree_name"] = tree[0].get("name", "") if tree else ""
        types.append(entry)
    result["types"] = types
    object_count = meta.i32()
    result["object_count"] = object_count
    objects = []
    for _ in range(object_count):
        if header["version"] >= 22:
            meta.align(4)
        entry = {"path_id": meta.i64()}
        entry["byte_start"] = meta.i64() if header["version"] >= 22 else meta.u32()
        entry["byte_size"] = meta.u32()
        entry["type_id"] = meta.i32()
        if 0 <= entry["type_id"] < type_count:
            entry["class"] = CLASS_NAMES.get(types[entry["type_id"]]["class_id"], "")
            entry["class_id"] = types[entry["type_id"]]["class_id"]
        objects.append(entry)
    result["objects"] = objects
    result["classes"] = sorted({o.get("class", "") for o in objects if o.get("class")})
    return result


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 1
    out = [parse(path) for path in argv[1:]]
    for item in out:
        print(json.dumps(item, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
