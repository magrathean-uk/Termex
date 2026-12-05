#!/usr/bin/env python3
"""Independent RFC 10042 / RFC 4253 synthetic known-answer vectors (Python stdlib)."""
import hashlib
import json
import struct

def string(data):
    return struct.pack('>I', len(data)) + data

def digest(data):
    return hashlib.sha256(data).digest()

client = bytes((i * 7 + 3) % 256 for i in range(1216))
server = bytes((i * 11 + 5) % 256 for i in range(1120))
prefix = b''.join(map(string, [b'SSH-2.0-client', b'SSH-2.0-server', b'\x14client-kexinit', b'\x14server-kexinit', b'\x00\x00\x00\x0bssh-ed25519host-key', client, server]))
results = {}
for name, k in [('leading_zero', bytes([0]) + bytes(range(1, 32))), ('high_bit', bytes([0x80]) + bytes(range(1, 32)))]:
    encoded_k = string(k)
    h = digest(prefix + encoded_k)
    session = bytes(range(32, 64)) if name == 'high_bit' else h
    keys = {}
    for letter in b'ABCDEF':
        first = digest(encoded_k + h + bytes([letter]) + session)
        second = digest(encoded_k + h + first)
        keys[chr(letter)] = (first + second).hex()
    results[name] = {'h': h.hex(), 'session_id': session.hex(), 'keys': keys,
                     'mpint_h': digest(prefix + (string(k.lstrip(b'\x00')) if name == 'leading_zero' else string(b'\x00' + k))).hex()}
print(json.dumps(results, indent=2))
