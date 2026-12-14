#!/usr/bin/env python3
"""Writes a Finder .DS_Store and custom volume icon metadata directly onto a mounted HFS+ DMG volume.

Pure Python standard library only — no AppleScript, no Finder GUI session, no third-party packages. That keeps
DMG packaging deterministic on headless macOS GitHub Actions runners and never opens or focuses Finder on a
developer's Mac.

Usage:
    python3 macos/dmg-layout.py <mount_point> <volume_name> <bg_rel_path>
    python3 macos/dmg-layout.py --verify <mount_point>
"""
import os
import plistlib
import struct
import subprocess
import sys

MAC_EPOCH = 2082844800  # seconds between 1904-01-01 and 1970-01-01

# Window and icon geometry matching brand/dmg.html (660×400 content area + 28 pt Finder title bar).
WIN_X, WIN_Y = 200, 120
WIN_W, WIN_H = 660, 400
TITLE_BAR_H = 28
ICON_SIZE = 128.0
TEXT_SIZE = 13.0
APP_POS = (178, 200)
APPLICATIONS_POS = (482, 200)
# Petal pink (#d9367f): fills any few-pixel title-bar height difference seamlessly.
BG_RGB = (217.0 / 255.0, 54.0 / 255.0, 127.0 / 255.0)


def mac_time(ts: float) -> int:
    return max(0, int(ts) + MAC_EPOCH) & 0xFFFFFFFF


def build_alias_v2(vol_name: str, rel_path: str, vol_stat, parent_stat, file_stat) -> bytes:
    """Builds a macOS Alias v2 record pointing to `rel_path` on HFS+ volume `vol_name`."""
    rel_clean = rel_path.lstrip("/")
    filename = os.path.basename(rel_clean)
    parent_name = os.path.basename(os.path.dirname(rel_clean))
    carbon_path = vol_name + ":" + rel_clean.replace("/", ":")
    vol_mount = "/Volumes/" + vol_name
    vol_b = vol_name.encode("mac_roman", "replace")[:27]
    file_b = filename.encode("mac_roman", "replace")[:63]

    tags = []

    def add_tag(code: int, data: bytes) -> None:
        pad = b"\x00" if len(data) % 2 else b""
        tags.append(struct.pack(">hH", code, len(data)) + data + pad)

    add_tag(0, parent_name.encode("mac_roman", "replace"))
    add_tag(1, struct.pack(">I", parent_stat.st_ino))
    add_tag(2, carbon_path.encode("mac_roman", "replace"))
    add_tag(14, struct.pack(">H", len(filename)) + filename.encode("utf-16-be"))
    add_tag(15, struct.pack(">H", len(vol_name)) + vol_name.encode("utf-16-be"))
    add_tag(18, ("/" + rel_clean).encode("utf-8"))
    add_tag(19, vol_mount.encode("utf-8"))
    tags.append(struct.pack(">hH", -1, 0))

    extra = b"".join(tags)
    total_len = 150 + len(extra)
    header = struct.pack(
        ">IHhhB27sI2shIB63sII4s4shhIH10s",
        0,                                              # app info
        total_len,                                      # record size
        2,                                              # alias version 2
        0,                                              # kind: file
        len(vol_b), vol_b.ljust(27, b"\x00"),           # volume name (Pascal string)
        mac_time(getattr(vol_stat, "st_birthtime", vol_stat.st_mtime)),
        b"H+",                                          # HFS+ signature
        5,                                              # disk type: other / disk image
        parent_stat.st_ino,                             # parent directory CNID
        len(file_b), file_b.ljust(63, b"\x00"),         # file name (Pascal string)
        file_stat.st_ino,                               # file CNID
        mac_time(getattr(file_stat, "st_birthtime", file_stat.st_mtime)),
        b"\x00\x00\x00\x00",                            # file type
        b"\x00\x00\x00\x00",                            # file creator
        -1, -1,                                         # nlvl_from, nlvl_to
        0x00000D02,                                     # volume attributes
        0,                                              # volume fs id
        b"\x00" * 10,                                   # reserved
    )
    assert len(header) == 150
    return header + extra


def encode_record(name: str, code: bytes, kind: bytes, value) -> bytes:
    name_u16 = name.encode("utf-16-be")
    head = struct.pack(">I", len(name)) + name_u16 + code + kind
    if kind == b"blob":
        return head + struct.pack(">I", len(value)) + value
    if kind == b"long":
        return head + struct.pack(">I", value)
    if kind == b"type":
        assert len(value) == 4
        return head + value
    raise ValueError(f"unsupported DS_Store type: {kind!r}")


def build_ds_store(records: list[tuple[str, bytes, bytes, object]]) -> bytes:
    """Packs sorted records into a minimal, spec-compliant .DS_Store Buddy allocator + B-tree file."""
    # Finder sorts B-tree keys by case-insensitive UTF-16 code units, then 4-byte structure ID.
    ordered = sorted(records, key=lambda r: (r[0].lower().encode("utf-16-be"), r[1]))

    # B-tree leaf node (block 2, 4096 bytes at buddy offset 0x2000).
    leaf = bytearray(struct.pack(">II", 0, len(ordered)))
    for name, code, kind, value in ordered:
        leaf.extend(encode_record(name, code, kind, value))
    if len(leaf) > 0x1000:
        raise ValueError(f"DS_Store leaf node exceeded 4096 bytes ({len(leaf)})")
    leaf.extend(b"\x00" * (0x1000 - len(leaf)))

    # DSDB superblock (block 1, 32 bytes at buddy offset 0x20).
    dsdb = struct.pack(">IIIII", 2, 0, len(ordered), 1, 0x1000).ljust(0x20, b"\x00")

    # Allocator root block (block 0, 2048 bytes at buddy offset 0x1000).
    # Buddy addresses encode (offset | log2(size)).
    offsets = [0x1000 | 11, 0x20 | 5, 0x2000 | 12] + [0] * 253
    root = bytearray(struct.pack(">II", 3, 0))
    for addr in offsets:
        root.extend(struct.pack(">I", addr))
    # Table of contents: single entry "DSDB" -> block 1.
    root.extend(struct.pack(">IB", 1, 4) + b"DSDB" + struct.pack(">I", 1))
    # 32 free lists (buckets 2^0 .. 2^31) accounting for all unused ranges in [0, 0x3000).
    free = {
        6: [0x40],
        7: [0x80],
        8: [0x100],
        9: [0x200],
        10: [0x400],
        11: [0x800, 0x1800],
    }
    for k in range(32):
        items = free.get(k, [])
        root.extend(struct.pack(">I", len(items)))
        for off in items:
            root.extend(struct.pack(">I", off))
    assert len(root) <= 0x800
    root.extend(b"\x00" * (0x800 - len(root)))

    # Assemble file: 4-byte alignment word + 0x3000-byte Buddy address space.
    buf = bytearray(4 + 0x3000)
    buf[0:4] = struct.pack(">I", 1)
    # Buddy header at offset 0 (file bytes 4..36).
    buf[4:36] = struct.pack(">4sIII16s", b"Bud1", 0x1000, 0x800, 0x1000, b"\x00" * 16)
    buf[4 + 0x20 : 4 + 0x40] = dsdb
    buf[4 + 0x1000 : 4 + 0x1800] = root
    buf[4 + 0x2000 : 4 + 0x3000] = leaf
    return bytes(buf)


def set_finder_flags(path: str, flags: int) -> None:
    """Sets FinderInfo flags (bytes 8..9, big-endian) via macOS's built-in xattr."""
    info = bytearray(32)
    struct.pack_into(">H", info, 8, flags)
    subprocess.check_call(["xattr", "-wx", "com.apple.FinderInfo", info.hex(), path])


def apply_layout(mount_point: str, vol_name: str, bg_rel: str) -> None:
    bg_path = os.path.join(mount_point, bg_rel.lstrip("/"))
    if not os.path.isfile(bg_path):
        raise FileNotFoundError(f"background image not found at {bg_path}")

    vol_stat = os.stat(mount_point)
    parent_stat = os.stat(os.path.dirname(bg_path))
    file_stat = os.stat(bg_path)
    alias = build_alias_v2(vol_name, bg_rel, vol_stat, parent_stat, file_stat)

    bwsp = plistlib.dumps(
        {
            "ContainerShowSidebar": False,
            "ShowPathbar": False,
            "ShowSidebar": False,
            "ShowStatusBar": False,
            "ShowTabView": False,
            "ShowToolbar": False,
            "WindowBounds": f"{{{{{WIN_X}, {WIN_Y}}}, {{{WIN_W}, {WIN_H + TITLE_BAR_H}}}}}",
        },
        fmt=plistlib.FMT_BINARY,
    )
    icvp = plistlib.dumps(
        {
            "arrangeBy": "none",
            "backgroundColorBlue": BG_RGB[2],
            "backgroundColorGreen": BG_RGB[1],
            "backgroundColorRed": BG_RGB[0],
            "backgroundImageAlias": alias,
            "backgroundType": 2,
            "gridOffsetX": 0.0,
            "gridOffsetY": 0.0,
            "gridSpacing": 100.0,
            "iconSize": ICON_SIZE,
            "labelOnBottom": True,
            "showIconPreview": True,
            "showItemInfo": False,
            "textSize": TEXT_SIZE,
            "viewOptionsVersion": 1,
        },
        fmt=plistlib.FMT_BINARY,
    )
    fwi0 = struct.pack(">HHHH4sHH", WIN_Y, WIN_X, WIN_Y + WIN_H, WIN_X + WIN_W, b"icnv", 0, 0)
    iloc_app = struct.pack(">IIII", APP_POS[0], APP_POS[1], 0xFFFFFFFF, 0xFFFF0000)
    iloc_apps = struct.pack(">IIII", APPLICATIONS_POS[0], APPLICATIONS_POS[1], 0xFFFFFFFF, 0xFFFF0000)

    records = [
        (".", b"bwsp", b"blob", bwsp),
        (".", b"fwi0", b"blob", fwi0),
        (".", b"icvp", b"blob", icvp),
        (".", b"vSrn", b"long", 1),
        (".", b"vstl", b"type", b"icnv"),
        ("Applications", b"Iloc", b"blob", iloc_apps),
        ("Petal.app", b"Iloc", b"blob", iloc_app),
    ]
    ds_path = os.path.join(mount_point, ".DS_Store")
    with open(ds_path, "wb") as f:
        f.write(build_ds_store(records))

    # Mark volume root as having a custom icon (.VolumeIcon.icns), and mark hidden helper files invisible.
    if os.path.isfile(os.path.join(mount_point, ".VolumeIcon.icns")):
        set_finder_flags(mount_point, 0x0400)  # kHasCustomIcon
        set_finder_flags(os.path.join(mount_point, ".VolumeIcon.icns"), 0x4000)  # kIsInvisible
    bg_dir = os.path.dirname(bg_path)
    if os.path.abspath(bg_dir) != os.path.abspath(mount_point):
        set_finder_flags(bg_dir, 0x4000)  # kIsInvisible


def verify_layout(mount_point: str) -> None:
    """Reads back .DS_Store and FinderInfo from a mounted DMG and checks every expected field."""
    ds_path = os.path.join(mount_point, ".DS_Store")
    data = open(ds_path, "rb").read()
    assert data[:4] == b"\x00\x00\x00\x01"
    magic, root_off, root_sz, root_off2 = struct.unpack_from(">4sIII", data, 4)
    assert magic == b"Bud1" and root_off == root_off2 and root_sz == 0x800
    root_pos = 4 + root_off
    count, _ = struct.unpack_from(">II", data, root_pos)
    addrs = [struct.unpack_from(">I", data, root_pos + 8 + 4 * i)[0] for i in range(count)]
    dsdb_off = 4 + (addrs[1] & ~0x1F)
    leaf_id, levels, rec_count, node_count, page_sz = struct.unpack_from(">IIIII", data, dsdb_off)
    assert leaf_id == 2 and levels == 0 and node_count == 1 and page_sz == 0x1000
    pos = 4 + (addrs[leaf_id] & ~0x1F)
    next_node, n = struct.unpack_from(">II", data, pos)
    assert next_node == 0 and n == rec_count
    pos += 8

    found = {}
    for _ in range(n):
        (name_len,) = struct.unpack_from(">I", data, pos)
        pos += 4
        name = data[pos : pos + 2 * name_len].decode("utf-16-be")
        pos += 2 * name_len
        code = data[pos : pos + 4]
        kind = data[pos + 4 : pos + 8]
        pos += 8
        if kind == b"blob":
            (blen,) = struct.unpack_from(">I", data, pos)
            pos += 4
            val = data[pos : pos + blen]
            pos += blen
        elif kind == b"long":
            (val,) = struct.unpack_from(">I", data, pos)
            pos += 4
        elif kind == b"type":
            val = data[pos : pos + 4]
            pos += 4
        else:
            raise AssertionError(f"unexpected type {kind!r}")
        found[(name, code)] = val

    bwsp = plistlib.loads(found[(".", b"bwsp")])
    assert bwsp["ShowToolbar"] is False and bwsp["ShowSidebar"] is False
    icvp = plistlib.loads(found[(".", b"icvp")])
    assert icvp["backgroundType"] == 2 and icvp["iconSize"] == ICON_SIZE
    assert len(icvp["backgroundImageAlias"]) >= 150
    assert struct.unpack_from(">II", found[("Petal.app", b"Iloc")], 0) == APP_POS
    assert struct.unpack_from(">II", found[("Applications", b"Iloc")], 0) == APPLICATIONS_POS

    info_hex = subprocess.check_output(["xattr", "-px", "com.apple.FinderInfo", mount_point], text=True)
    info = bytes.fromhex("".join(info_hex.split()))
    flags = struct.unpack_from(">H", info, 8)[0]
    assert flags & 0x0400, f"expected kHasCustomIcon (0x0400), got {flags:#06x}"
    print(f"verified .DS_Store ({n} records), icon layout, background alias ({len(icvp['backgroundImageAlias'])} B), and volume icon flag")


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--verify":
        verify_layout(sys.argv[2])
    elif len(sys.argv) == 4:
        apply_layout(sys.argv[1], sys.argv[2], sys.argv[3])
    else:
        print("usage: dmg-layout.py <mount_point> <volume_name> <bg_rel_path> | --verify <mount_point>", file=sys.stderr)
        sys.exit(2)
