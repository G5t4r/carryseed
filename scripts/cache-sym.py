#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Resolve unslid addresses in fwprep's modern arm64e split cache.

Layout references: dyld_cache_format.h (dyld_cache_header, dyld_subcache_entry,
dyld_cache_mapping_info, dyld_cache_image_info), Mach-O loader.h and nlist.h.
No local-symbol companion is needed. The nearest name can be in an earlier
function when private symbols have been stripped.
"""
import argparse
import mmap
from bisect import bisect_right
from pathlib import Path
from struct import unpack_from


def mapped(path):
    with path.open('rb') as f:
        data = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
    if not data[:16].startswith(b'dyld_v1'):
        raise ValueError(f'invalid cache header in {path}')
    return data


def string(data, pos):
    return data[pos:data.find(b'\0', pos)].decode(errors='replace')


def uleb(data, pos):
    value = 0
    for shift in range(0, 64, 7):
        byte = data[pos]
        pos += 1
        value |= (byte & 127) << shift
        if byte < 128:
            return value, pos
    raise ValueError('invalid ULEB128')


def exports(data, base):
    stack = [(0, b'')]
    while stack:
        pos, prefix = stack.pop()
        size, pos = uleb(data, pos)
        end = pos + size
        if size:
            flags, pos = uleb(data, pos)
            # Reexports have no local address. Absolute values are not offsets.
            if not flags & 8 and flags & 3 != 2:
                value, _ = uleb(data, pos)
                yield base + value, prefix.decode(errors='replace')
        pos = end + 1
        for _ in range(data[end]):
            stop = data.index(b'\0', pos)
            name = prefix + data[pos:stop]
            child, pos = uleb(data, stop + 1)
            stack.append((child, name))


class Cache:
    def __init__(self, path):
        main = mapped(path)
        self.maps = []
        offset, count = unpack_from('<II', main, 0x188)
        self.add_maps(main)
        for i in range(count):
            entry = offset + i * 56
            sub = mapped(Path(str(path) + string(main, entry + 24)))
            if sub[88:104] != main[entry:entry + 16]:
                raise ValueError('subcache UUID mismatch')
            self.add_maps(sub)

        offset, count = unpack_from('<II', main, 0x1c0)
        self.images = {}
        for i in range(count):
            base, name = unpack_from('<Q16xI', main, offset + i * 32)
            self.images[base] = Path(string(main, name)).name

    def add_maps(self, data):
        offset, count = unpack_from('<II', data, 16)
        for i in range(count):
            addr, size, fileoff = unpack_from('<QQQ', data, offset + i * 32)
            self.maps.append((addr, addr + size, data, fileoff))

    def locate(self, addr):
        for start, end, data, offset in self.maps:
            if start <= addr < end:
                return data, offset + addr - start
        raise ValueError(f'unmapped cache address {addr:#x}')

    def commands(self, base):
        data, pos = self.locate(base)
        count, = unpack_from('<I', data, pos + 16)
        pos += 32
        for _ in range(count):
            cmd, size = unpack_from('<II', data, pos)
            yield cmd, data[pos:pos + size]
            pos += size

    def symbols(self, base):
        trie = table = link = starts = None
        for cmd, raw in self.commands(base):
            if cmd == 0x19 and raw[8:24].rstrip(b'\0') == b'__LINKEDIT':
                vm, fileoff = unpack_from('<Q8xQ', raw, 24)
                link = vm - fileoff
            elif cmd == 2:
                table = unpack_from('<4I', raw, 8)
            elif cmd == 0x26:  # LC_FUNCTION_STARTS
                starts = unpack_from('<II', raw, 8)
            elif cmd in (0x80000033, 0x80000022):
                trie = unpack_from('<II', raw, 8 if cmd == 0x80000033 else 40)
        if link is None:
            return
        if starts and starts[1]:
            data, pos = self.locate(link + starts[0])
            end = pos + starts[1]
            addr = base
            while pos < end:
                delta, pos = uleb(data, pos)
                if not delta:
                    break
                addr += delta
                yield addr, None
        if trie and trie[1]:
            data, pos = self.locate(link + trie[0])
            yield from exports(data[pos:pos + trie[1]], base)
        if table and table[1]:
            symoff, count, stroff, _ = table
            data, pos = self.locate(link + symoff)
            strings, start = self.locate(link + stroff)
            for i in range(count):
                index, kind, addr = unpack_from('<IB3xQ', data, pos + i * 16)
                if index and kind & 0xee == 0x0e:  # N_SECT, including private externs
                    name = string(strings, start + index)
                    if name and name != '<redacted>':
                        yield addr, name

    def resolve(self, addresses):
        results = {}
        shared = set()
        for base, image in self.images.items():
            hits = {}
            for cmd, raw in self.commands(base):
                if cmd != 0x19:
                    continue
                segment = raw[8:24].rstrip(b'\0').decode()
                start, size = unpack_from('<QQ', raw, 24)
                for addr in addresses:
                    if not start <= addr < start + size:
                        continue
                    if segment == '__LINKEDIT':
                        shared.add(addr)
                        continue
                    hits[addr] = segment
                    count, = unpack_from('<I', raw, 64)
                    for i in range(count):
                        name, vm, length = unpack_from('<16s16xQQ', raw, 72 + i * 80)
                        if vm <= addr < vm + length:
                            hits[addr] += ',' + name.rstrip(b'\0').decode()
                            break
            if hits:
                names = []
                starts = []
                for value, name in self.symbols(base):
                    if name is None:
                        starts.append(value)
                    else:
                        names.append((value, name))
                for addr, section in hits.items():
                    value, name = max(((v, n) for v, n in names if v <= addr),
                                      default=(base, '<image>'))
                    # A stripped function may be far from the nearest named one.
                    i = bisect_right(starts, addr)
                    if section == '__TEXT,__text' and i and starts[i - 1] > value:
                        entry = starts[i - 1]
                        section += f' function {entry:#x}+{addr-entry:#x}'
                    results[addr] = f'{image} {name}+{addr-value:#x} [{section}]'
            if results.keys() | shared >= addresses:
                break
        for addr in shared:
            results[addr] = '<shared> [__LINKEDIT]'
        return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('addr', nargs='+', type=lambda s: int(s, 16), metavar='ADDR')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    path = root / 'work/fw/24B156-iPhone14,7/24B156__iPhone14,7/dyld_shared_cache_arm64e'
    try:
        results = Cache(path).resolve(set(args.addr))
    except (OSError, ValueError) as exc:
        parser.error(str(exc))
    for addr in args.addr:
        print(f'{addr:#x}', results.get(addr, '<no unique image>'))


if __name__ == '__main__':
    main()
