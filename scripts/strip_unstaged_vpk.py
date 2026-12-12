#!/usr/bin/env python3
"""csARM r384n: strip unstaged-chunk entries from pak01_dir.vpk.

Run 394 verdict: the loose patch files ARE on the device (ls + md5 verified),
but the engine still prints 'Error reading texture header' for exactly the
paths that exist as pak01_dir.vpk entries - the dir entry SHADOWS the loose
file, the entry's chunk is not staged, so Open fails.  Files that are NOT in
the dir VPK load fine from loose (5 of the 19 fixed in 393 prove it).

Fix: rebuild pak01_dir.vpk keeping only entries whose data is actually
available:
  - archive index 0x7fff (file lives in the dir itself, incl. preload), or
  - archive index in the staged chunk list (the vpk_phone_set.py output).
Everything else is removed, so the engine cleanly falls back to loose files
or error fallbacks instead of zero-filled garbage (kills 'Error unserializing
VTF', 'Not a RIFF File', zero-data models).

VPK v2 layout handled: header(28) | tree | archive_md5_section (per-chunk
hashes, unchanged - chunks are untouched) | other_md5_section (3 x MD5:
tree, file_data_section, archive_md5_section - recomputed) | signature.

Usage: strip_unstaged_vpk.py <in_dir.vpk> <chunk_list.txt> <out_dir.vpk>
  chunk_list.txt: vpk_phone_set.py output, lines like 'pak01_002.vpk'
"""
import hashlib, re, struct, sys, zlib

in_path, list_path, out_path = sys.argv[1], sys.argv[2], sys.argv[3]
data = open(in_path, 'rb').read()
magic, version, tree_size = struct.unpack_from('<III', data, 0)
assert magic == 0x55aa1234 and version == 2, f'unsupported vpk: v{version}'
fdata_sz, amd5_sz, omd5_sz, sig_sz = struct.unpack_from('<IIII', data, 12)
hdr = 28

staged = set(int(m) for m in
             (re.findall(r'pak01_(\d{3})\.vpk', open(list_path).read())))

def cstr(buf, p):
    e = buf.index(b'\x00', p)
    return buf[p:e], e + 1

# --- pass 1: walk the tree, collect entries ---
tree = data[hdr:hdr + tree_size]
pos = 0
entries = []   # (ext, path, name, raw_entry_bytes, ai, preload_bytes)
while True:
    ext, pos = cstr(tree, pos)
    if not ext:
        break
    while True:
        path_, pos = cstr(tree, pos)
        if not path_:
            break
        while True:
            name, pos = cstr(tree, pos)
            if not name:
                break
            start = pos
            crc, preload, ai, fo, sz = struct.unpack_from('<IHHII', tree, pos)
            pos += 16
            term, = struct.unpack_from('<H', tree, pos)
            pos += 2
            if term == 0x7fff:
                ai, fo = struct.unpack_from('<HI', tree, pos)
                pos += 6
            pre = tree[pos:pos + preload]
            pos += preload
            raw = tree[start:pos]
            entries.append((ext, path_, name, raw, ai, pre, sz))

kept = [e for e in entries if e[4] == 0x7fff or e[4] in staged]
dropped = len(entries) - len(kept)

# --- pass 2: rebuild the tree, preserving original entry bytes verbatim ---
# group kept entries by (ext, path), preserving first-appearance order
groups = {}          # (ext, path) -> [name + raw, ...]
ext_order = []       # ext -> [paths] in order
for ext, path_, name, raw, ai, pre, sz in kept:
    if ext not in groups:
        groups[ext] = {}
        ext_order.append(ext)
    if path_ not in groups[ext]:
        groups[ext][path_] = []
    groups[ext][path_].append(name + b'\x00' + raw)

out = bytearray()
for ext in ext_order:
    out += ext + b'\x00'
    for path_ in groups[ext]:
        out += path_ + b'\x00'
        for item in groups[ext][path_]:
            out += item
        out += b'\x00'
    out += b'\x00'
out += b'\x00'
new_tree = bytes(out)

# --- sections ---
amd5 = data[hdr + tree_size: hdr + tree_size + amd5_sz]
tail = data[hdr + tree_size + amd5_sz + omd5_sz:]
new_omd5 = (hashlib.md5(new_tree).digest()
            + hashlib.md5(b'').digest()
            + hashlib.md5(amd5).digest())
assert len(new_omd5) == omd5_sz, f'omd5 size {len(new_omd5)} != {omd5_sz}'

new_tree_size = len(new_tree)
hdr_out = struct.pack('<IIIIIII', 0x55aa1234, 2, new_tree_size,
                      fdata_sz, amd5_sz, omd5_sz, sig_sz)
blob = hdr_out + new_tree + amd5 + new_omd5 + tail
open(out_path, 'wb').write(blob)

# --- self-verify: re-parse the output ---
chk = open(out_path, 'rb').read()
m, v, ts = struct.unpack_from('<III', chk, 0)
assert m == 0x55aa1234 and ts == len(new_tree), f'tree_size mismatch {ts} != {len(new_tree)}'
kpos = 28
kcnt = 0
while True:
    ext, kpos = cstr(chk, kpos)
    if not ext:
        break
    while True:
        p_, kpos = cstr(chk, kpos)
        if not p_:
            break
        while True:
            n_, kpos = cstr(chk, kpos)
            if not n_:
                break
            crc, preload, ai, fo, sz = struct.unpack_from('<IHHII', chk, kpos)
            kpos += 16
            t, = struct.unpack_from('<H', chk, kpos)
            kpos += 2
            if t == 0x7fff:
                ai, fo = struct.unpack_from('<HI', chk, kpos)
                kpos += 6
            assert ai == 0x7fff or ai in staged, f'entry kept with unstaged chunk {ai}'
            kpos += preload
            kcnt += 1
# kept entry set must match pass-1 filter exactly
want = {(e[0], e[1], e[2], e[4], e[6]) for e in entries if e[4] == 0x7fff or e[4] in staged}
print(f'r384n strip: {len(entries)} entries -> kept {kcnt} (dropped {dropped}), '
      f'staged chunks: {len(staged)}, tree {tree_size} -> {new_tree_size} bytes')
assert kcnt == len(want), f'verify count {kcnt} != {len(want)}'
assert len(out_path) > 0
print('self-verify OK')
