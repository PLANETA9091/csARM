#!/usr/bin/env python3
"""csARM r368: extract panorama SVGs from the pak01 vpk set.

Usage: extract_vpk_icons.py <pak01_dir.vpk> <out_dir> [prefix]

Extracts every materials/panorama/images/**.svg entry (icons/ui, etc.) into
<out_dir>/ preserving the depot subpath, reading payload bytes from the
sibling pak01_###.vpk chunks (or the dir vpk itself for 0x7fff entries).
CRC-checked; prints a coverage summary.  Exit 0 even when nothing matches
(icons then come from the fallback mirror in pano_menu_build.py).
"""
import os, struct, sys, zlib

def parse_dir(path):
    data = open(path, 'rb').read()
    magic, version, tree_size = struct.unpack_from('<III', data, 0)
    assert magic == 0x55aa1234, f'not a vpk dir: {magic:#x}'
    off = 12 + 16 if version == 2 else 12
    def cstr(buf, p):
        e = buf.index(b'\x00', p)
        return buf[p:e].decode('utf-8', 'replace'), e + 1
    files = []
    pos = off
    while True:
        ext, pos = cstr(data, pos)
        if not ext:
            break
        while True:
            path_, pos = cstr(data, pos)
            if not path_:
                break
            while True:
                name, pos = cstr(data, pos)
                if not name:
                    break
                crc, preload, ai, fo, sz = struct.unpack_from('<IHHII', data, pos)
                pos += 16
                term, = struct.unpack_from('<H', data, pos)
                pos += 2
                if term == 0x7fff:
                    ai, fo = struct.unpack_from('<HI', data, pos)
                    pos += 6
                pos += preload
                files.append((f'{path_}/{name}.{ext}', ai, fo, sz, crc))
    return files

def main():
    dir_vpk = sys.argv[1]
    out_dir = sys.argv[2]
    prefix = (sys.argv[3] if len(sys.argv) > 3 else 'materials/panorama/images/').lower()
    files = parse_dir(dir_vpk)
    base = os.path.dirname(os.path.abspath(dir_vpk))
    wanted = [(p, a, fo, sz, crc) for p, a, fo, sz, crc in files
              if p.lower().startswith(prefix) and p.lower().endswith('.svg')]
    print(f'panorama svg entries: {len(wanted)}')
    chunks = {}
    n_ok = n_crc = 0
    for p, a, fo, sz, crc in wanted:
        try:
            if a == 0x7fff:
                data = open(dir_vpk, 'rb').read()[fo:fo + sz]
            else:
                cp = os.path.join(base, f'pak01_{a:03d}.vpk')
                if not os.path.isfile(cp):
                    continue
                if a not in chunks:
                    chunks[a] = open(cp, 'rb').read()
                data = chunks[a][fo:fo + sz]
        except Exception as e:
            print(f'  read fail {p}: {e}')
            continue
        if zlib.crc32(data) & 0xffffffff != crc:
            n_crc += 1
            continue
        dst = os.path.join(out_dir, p)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        with open(dst, 'wb') as f:
            f.write(data)
        n_ok += 1
    print(f'extracted: {n_ok} svg (crc fail: {n_crc})')
    n_ui = sum(1 for p, *_ in wanted
               if os.path.isfile(os.path.join(out_dir, p)))
    print(f'present in out: {n_ui}')

if __name__ == '__main__':
    main()
