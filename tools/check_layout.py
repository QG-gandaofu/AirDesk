"""Offline preflight for the unmodified 4 MiB AB layout and released 0.6 app.
Never opens the serial port or writes to the board. Run in a fresh private folder.
"""
import argparse
import hashlib
from pathlib import Path
import struct
import zlib

APP_SHA = '9801de6afface7e66fc4c25396684d43a600959b8f8f80049c30af86a92b4b91'
FLASH = 0x400000
START, END = 0x10000, 0xBA000


def require(ok, reason):
    if not ok:
        raise SystemExit("STOP: " + reason)


def check(a, b, app):
    require(len(a) == FLASH and a == b, "two identical 4 MiB backups required")
    require(len(app) == 694736 and hashlib.sha256(app).hexdigest() == APP_SHA,
            "not the released AirNode 0.6 app")
    table = a[0x8000:0x9000]
    expected = [(1, 2, 0x9000, 0x4000), (1, 0, 0xd000, 0x2000),
                (1, 1, 0xf000, 0x1000), (0, 16, START, 0x180000),
                (0, 17, 0x190000, 0x180000)]
    for i, entry in enumerate(expected):
        require(struct.unpack_from('<HBBII', table, 32*i) == (0x50aa, *entry)
                and table[32*i+28:32*i+32] == bytes(4), "partition layout or flags")
    pos = 32*len(expected)
    require(table[pos:pos+2] == b'\xeb\xeb' and
            table[pos+16:pos+32] == hashlib.md5(table[:pos]).digest(), "table MD5")
    ota = a[0xd000:0xd020]
    require(struct.unpack_from('<I', ota)[0] == 1 and
            struct.unpack_from('<I', ota, 24)[0] == 2 and
            zlib.crc32(ota[:4], 0xffffffff) == struct.unpack_from('<I', ota, 28)[0]
            and a[0xe000:0xe020] == b'\xff'*32, "unexpected OTA selection")
    require(a[START] == a[0x100000] == 0xe9, "unexpected application headers")
    require(a[0x3fe000:] == b'\xff'*8192, "settings sectors are not blank")
    return a[START:END]


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ('first', 'second', 'image'):
        parser.add_argument(key, type=Path)
    args = parser.parse_args()
    data = check(*(p.read_bytes() for p in (args.first, args.second, args.image)))
    dest = Path('rollback-app.bin')
    if not dest.exists():
        with dest.open('xb') as f:
            f.write(data)
    require(dest.read_bytes() == data, "rollback file conflicts or is incomplete")
    print("PASS: tested layout, rollback SHA256", hashlib.sha256(data).hexdigest())
    print("Also verify chip, Secure Boot and Flash Encryption separately.")
