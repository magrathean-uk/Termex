#!/usr/bin/env python3
"""Writes seeds for the mosh targets into fuzz/seeds/mosh-terminal and fuzz/seeds/mosh-fragment (stdlib only).
Usage: python3 fuzz/mosh/mkseeds.py   (run from anywhere; paths are relative to this file)"""
import os, struct, zlib

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "seeds")


def put(target, name, data):
    d = os.path.join(OUT, target)
    os.makedirs(d, exist_ok=True)
    assert len(data) < 65536
    with open(os.path.join(d, name), "wb") as f:
        f.write(data)


def varint(n):
    out = bytearray()
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


def fld_varint(num, val):
    return varint(num << 3) + varint(val)


def fld_bytes(num, b):
    return varint(num << 3 | 2) + varint(len(b)) + b


# ---- mosh-terminal: [width][height][mode][host bytes] -------------------------------------------
ESC = b"\x1b"
terms = {
    "plain": b"hello world\r\nsecond line\r\n",
    "sgr": ESC + b"[1;31mred bold" + ESC + b"[0m plain " + ESC + b"[38;5;200mpalette" + ESC + b"[48;2;1;2;3mtruecolor" + ESC + b"[0m",
    "cursor-move": ESC + b"[10;20H" + ESC + b"[5A" + ESC + b"[3B" + ESC + b"[7C" + ESC + b"[2D" + b"x" + ESC + b"[H" + ESC + b"[2J",
    "erase": b"abcdef" + ESC + b"[3D" + ESC + b"[K" + ESC + b"[1K" + ESC + b"[2K" + ESC + b"[J" + ESC + b"[1J",
    "scroll-region": ESC + b"[5;10r" + b"\n" * 20 + ESC + b"[S" + ESC + b"[T" + ESC + b"M" + ESC + b"D" + ESC + b"[r",
    "altscreen": ESC + b"[?1049h" + b"alt" + ESC + b"[?1049l" + ESC + b"[?47h" + ESC + b"[?47l",
    "modes": ESC + b"[?25l" + ESC + b"[?7l" + ESC + b"[?1h" + ESC + b"[?2004h" + ESC + b"[?1000h" + ESC + b"[?1006h" + ESC + b"[?25h",
    "osc-title": ESC + b"]0;window title" + b"\x07" + ESC + b"]2;other" + ESC + b"\\",
    "osc-bad": ESC + b"]999;" + b"A" * 300 + b"\x07",
    "dcs": ESC + b"P1$r0m" + ESC + b"\\" + ESC + b"P" + b"q" + b"B" * 40 + ESC + b"\\",
    "utf8-wide": "漢字かな한글😀 é ‍".encode(),
    "utf8-bad": b"\xc3\x28\xa0\xa1\xe2\x28\xa1\xf0\x28\x8c\xbc" + b"ok",
    "tabs": b"\tx\tx" + ESC + b"H" + ESC + b"[g" + ESC + b"[3g" + ESC + b"[2I" + ESC + b"[Z",
    "insert-delete": b"abcdef\r" + ESC + b"[2@" + ESC + b"[3P" + ESC + b"[2L" + ESC + b"[2M" + ESC + b"[4X",
    "decaln": ESC + b"#8" + ESC + b"#3" + ESC + b"#4" + ESC + b"#5" + ESC + b"#6",
    "charset": ESC + b"(0" + b"lqqk" + ESC + b"(B" + ESC + b")0" + b"\x0e" + b"x" + b"\x0f",
    "reports": ESC + b"[5n" + ESC + b"[6n" + ESC + b"[c" + ESC + b">c" + ESC + b"[?6n" + ESC + b"Z",
    "save-restore": ESC + b"7" + ESC + b"[10;10H" + ESC + b"8" + ESC + b"[s" + ESC + b"[u" + ESC + b"c",
    "huge-params": ESC + b"[99999999999999999999;1H" + ESC + b"[;;;;;;;;;;;;;;;;;;;;;;;;;;m",
    "xterm-title-stack": ESC + b"[22;0t" + ESC + b"[23;0t" + ESC + b"[8;40;132t",
    "bell-bs": b"\x07\x08\x08\x08abc\x7f\x00\x1a\x18",
    "ris": ESC + b"c" + b"after reset" + ESC + b"[!p" + ESC + b"[?5h" + ESC + b"[?5l",
    "ansi-art": b"".join(ESC + b"[%d;%dH" % (r, c) + b"#" for r in range(1, 12) for c in range(1, 12, 3)),
    "long-line": b"x" * 3000,
    "wrap": b"y" * 200 + b"\r\n" + b"z" * 200,
    "cr-lf": b"\r\n" * 60 + b"end",
}
dims = [(80, 24), (1, 1), (2, 2), (132, 43), (255, 255), (20, 5)]
modes = [0, 1, 2, 3, 4, 7]
i = 0
for name, body in terms.items():
    w, h = dims[i % len(dims)]
    m = modes[i % len(modes)]
    put("mosh-terminal", name, bytes([w, h, m]) + body)
    i += 1
put("mosh-terminal", "empty-mode7", bytes([80, 24, 7]))
put("mosh-terminal", "bare-esc", bytes([80, 24, 0]) + ESC * 20)

# ---- mosh-fragment ---------------------------------------------------------------------------------
# Instruction (transportinstruction.proto): protocol_version=1 old_num=2 new_num=3 ack_num=4 throwaway_num=5 diff=6 chaff=7
def instruction(diff=b"", old=0, new=1, ack=0, throw=0, chaff=b""):
    b = fld_varint(1, 2) + fld_varint(2, old) + fld_varint(3, new) + fld_varint(4, ack) + fld_varint(5, throw)
    if diff:
        b += fld_bytes(6, diff)
    if chaff:
        b += fld_bytes(7, chaff)
    return b


# HostMessage: repeated Instruction (field 1); Instruction extensions: hostbytes=2 {hoststring=4},
# resize=3 {width=5,height=6}, echoack=7 {echo_ack_num=8}
def host_message(*insts):
    return b"".join(fld_bytes(1, i) for i in insts)


hostbytes = lambda s: fld_bytes(2, fld_bytes(4, s))
resize = lambda w, h: fld_bytes(3, fld_varint(5, w) + fld_varint(6, h))
echoack = lambda n: fld_bytes(7, fld_varint(8, n))
# UserMessage: repeated Instruction (field 1); extensions keystroke=2 {keys=4}, mousemove? resize=3 {width=5,height=6}
keystroke = lambda s: fld_bytes(2, fld_bytes(4, s))

diffs = {
    "hello": host_message(hostbytes(b"hello\r\n")),
    "resize": host_message(resize(100, 30), hostbytes(b"after resize")),
    "echoack": host_message(echoack(7), hostbytes(ESC + b"[31mred")),
    "empty": host_message(),
}
for name, d in diffs.items():
    inst = instruction(diff=d, old=0, new=2)
    # mode 0: raw fragment (id u64, final|num u16, payload)
    frag = struct.pack(">QH", 0x1122334455667788, 0x8000) + inst
    put("mosh-fragment", "frag-%s" % name, bytes([0]) + frag)
    # mode 2: mtu hint (2 bytes) + instruction
    put("mosh-fragment", "fragmenter-%s" % name, bytes([2, 0, 80]) + inst)
    put("mosh-fragment", "fragmenter-big-%s" % name, bytes([2, 3, 0]) + instruction(diff=d + b"A" * 3000))
    # mode 3: zlib(Instruction)
    put("mosh-fragment", "zlib-%s" % name, bytes([3]) + zlib.compress(inst))
put("mosh-fragment", "zlib-garbage", bytes([3]) + zlib.compress(b"\xff\xff\xff\xff\xff"))
put("mosh-fragment", "zlib-bomb", bytes([3]) + zlib.compress(b"\x00" * 60000, 9))
put("mosh-fragment", "zlib-truncated", bytes([3]) + zlib.compress(instruction(diff=b"x" * 200))[:20])

# mode 1: records [u16 len][fragment]; fragments of one message, in and out of order, duplicates, mixed ids
inst_big = instruction(diff=host_message(hostbytes(b"Z" * 900)), old=3, new=4)
parts = [inst_big[i:i + 300] for i in range(0, len(inst_big), 300)]


def record(msg_id, num, final, payload):
    f = struct.pack(">QH", msg_id, num | (0x8000 if final else 0)) + payload
    return struct.pack(">H", len(f)) + f


ordered = b"".join(record(5, k, k == len(parts) - 1, p) for k, p in enumerate(parts))
reverse = b"".join(record(5, k, k == len(parts) - 1, p) for k, p in reversed(list(enumerate(parts))))
dup = ordered + record(5, 0, False, parts[0])
mixed = record(1, 0, False, b"abcdefghij") + record(2, 0, True, b"klmnopqrst") + record(1, 1, True, b"uvwxyz")
put("mosh-fragment", "assembly-ordered", bytes([1]) + ordered)
put("mosh-fragment", "assembly-reverse", bytes([1]) + reverse)
put("mosh-fragment", "assembly-dup", bytes([1]) + dup)
put("mosh-fragment", "assembly-mixed", bytes([1]) + mixed)
put("mosh-fragment", "assembly-single", bytes([1]) + record(9, 0, True, inst_big))

# mode 4: UserMessage
put("mosh-fragment", "user-keys", bytes([4]) + fld_bytes(1, keystroke(b"ls -l\r")))
put("mosh-fragment", "user-resize", bytes([4]) + fld_bytes(1, fld_bytes(3, fld_varint(5, 120) + fld_varint(6, 40))))
put("mosh-fragment", "user-mixed", bytes([4]) + fld_bytes(1, keystroke(b"a")) + fld_bytes(1, fld_bytes(3, fld_varint(5, 1) + fld_varint(6, 1))))
put("mosh-fragment", "user-empty", bytes([4]))
print("seeds written under", os.path.normpath(OUT))
