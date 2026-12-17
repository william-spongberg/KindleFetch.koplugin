#!/usr/bin/env python3
"""Makes the torrents in this folder, of files whose bytes spec/fixtures.lua's torrentFile makes too.

Usage: python3 spec/fixtures/torrents/make.py (needs transmission-create, for the v1 torrents)

- single.torrent: one file, made with transmission-create
- calibre.torrent: a folder laid out as Calibre lays its library out, and a few others, made with transmission-create
- hybrid.torrent: the same folder as a hybrid v1/v2 torrent, with pad files (BEP 47, 52), as qBittorrent makes them
- v2-only.torrent: the same folder as a v2-only torrent, which Kindle Fetch refuses

It prints each torrent's info hash, which the specs check theirs against.
"""

import hashlib
import math
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
PIECE_LENGTH = 16 * 1024
BLOCK = 16 * 1024

SINGLE = ("Persuasion.epub", 40000)
# the folder's files, by their paths in it, and sizes
LIBRARY = [
    ("Jane Austen/Pride and Prejudice (1)/Pride and Prejudice - Jane Austen.epub", 50000),
    ("Jane Austen/Pride and Prejudice (1)/cover.jpg", 3000),
    ("Jane Austen/Pride and Prejudice (1)/metadata.opf", 1500),
    ("Jane Austen/Emma (2)/Emma - Jane Austen.azw3", 20000),
    ("Mary Shelley/Frankenstein (3)/Frankenstein - Mary Shelley.pdf", 30000),
    ("Émile Zola/Germinal (4)/Germinal - Émile Zola.epub", 17000),
    ("Loose Books/Dracula.epub", 9000),
    (".DS_Store", 100),
]
STARTS = {"epub": b"PK\x03\x04", "pdf": b"%PDF-1.4\n", "jpg": b"\xff\xd8\xff\xe0"}


def content(path, size):
    """As spec/fixtures.lua's torrentFile: how the file starts, then its path over and over."""
    start = STARTS.get(path.rsplit(".", 1)[-1], b"")
    line = (path + "\n").encode()
    return (start + line * (size // len(line) + 2))[:size]


def bencode(value):
    if isinstance(value, int):
        return b"i%de" % value
    if isinstance(value, str):
        value = value.encode()
    if isinstance(value, bytes):
        return b"%d:%s" % (len(value), value)
    if isinstance(value, list):
        return b"l" + b"".join(bencode(item) for item in value) + b"e"
    if isinstance(value, dict):
        items = sorted((k.encode() if isinstance(k, str) else k, v) for k, v in value.items())
        return b"d" + b"".join(bencode(k) + bencode(v) for k, v in items) + b"e"
    raise TypeError(value)


def merkle_root(hashes, leaves):
    """The root of a tree of hashes, with zero leaves past them up to leaves (a power of 2), as BEP 52 says."""
    layer = list(hashes) + [bytes(32)] * (leaves - len(hashes))
    while len(layer) > 1:
        layer = [hashlib.sha256(layer[i] + layer[i + 1]).digest() for i in range(0, len(layer), 2)]
    return layer[0]


def v2_file(data):
    """A file's pieces root, and its piece layer where it's longer than a piece (BEP 52)."""
    blocks = [hashlib.sha256(data[i:i + BLOCK]).digest() for i in range(0, len(data), BLOCK)]
    per_piece = PIECE_LENGTH // BLOCK
    if len(data) <= PIECE_LENGTH:
        return merkle_root(blocks, 1 << max(0, math.ceil(math.log2(len(blocks))))), None
    pieces = [merkle_root(blocks[i:i + per_piece], per_piece) for i in range(0, len(blocks), per_piece)]
    pad = merkle_root([], per_piece)
    leaves = 1 << math.ceil(math.log2(len(pieces)))
    layer = pieces + [pad] * (leaves - len(pieces))
    while len(layer) > 1:
        layer = [hashlib.sha256(layer[i] + layer[i + 1]).digest() for i in range(0, len(layer), 2)]
    return layer[0], b"".join(pieces)


def make_v2(files, name, hybrid):
    """A v2 torrent of files (path, bytes), sorted as the file tree is, and with a v1 part and pad files if hybrid."""
    files = sorted(files, key=lambda f: f[0].encode())
    tree, layers, v1_files, run = {}, {}, [], b""
    for i, (path, data) in enumerate(files):
        root, layer = v2_file(data)
        node = tree
        for part in path.split("/"):
            node = node.setdefault(part, {})
        node[""] = {"length": len(data), "pieces root": root}
        if layer:
            layers[root] = layer
        v1_files.append({"length": len(data), "path": path.split("/")})
        run += data
        # a pad file after each but the last, so the next starts at a piece
        pad = -len(data) % PIECE_LENGTH
        if pad and i < len(files) - 1:
            v1_files.append({"attr": "p", "length": pad, "path": [".pad", str(pad)]})
            run += bytes(pad)
    info = {"file tree": tree, "meta version": 2, "name": name, "piece length": PIECE_LENGTH}
    if hybrid:
        info["files"] = v1_files
        info["pieces"] = b"".join(
            hashlib.sha1(run[i:i + PIECE_LENGTH]).digest() for i in range(0, len(run), PIECE_LENGTH)
        )
    return {"created by": "make.py", "info": info, "piece layers": layers}


def write_files(folder, files):
    for path, size in files:
        full = os.path.join(folder, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "wb") as f:
            f.write(content(path, size))


def info_hash(torrent_path):
    with open(torrent_path, "rb") as f:
        data = f.read()
    # the info dictionary's bytes as written, which are what's hashed
    start = data.index(b"4:info") + 6
    return hashlib.sha1(data[start:skip(data, start)]).hexdigest()


def skip(data, pos):
    """Where the bencoded value starting at pos ends."""
    c = data[pos:pos + 1]
    if c == b"i":
        return data.index(b"e", pos) + 1
    if c in (b"l", b"d"):
        pos += 1
        while data[pos:pos + 1] != b"e":
            pos = skip(data, pos)
        return pos + 1
    colon = data.index(b":", pos)
    return colon + 1 + int(data[pos:colon])


def main():
    if not shutil.which("transmission-create"):
        sys.exit("transmission-create is needed, for the v1 torrents")
    work = tempfile.mkdtemp()
    try:
        write_files(work, [SINGLE])
        books = os.path.join(work, "Books")
        write_files(books, LIBRARY)
        for name, source in (("single.torrent", os.path.join(work, SINGLE[0])), ("calibre.torrent", books)):
            out = os.path.join(HERE, name)
            if os.path.exists(out):
                os.remove(out)
            subprocess.run(
                ["transmission-create", "-o", out, "-s", str(PIECE_LENGTH // 1024), "-c", "Kindle Fetch spec", source],
                check=True,
                stdout=subprocess.DEVNULL,
            )
        files = [(path, content(path, size)) for path, size in LIBRARY]
        for name, hybrid in (("hybrid.torrent", True), ("v2-only.torrent", False)):
            with open(os.path.join(HERE, name), "wb") as f:
                f.write(bencode(make_v2(files, "Books", hybrid)))
        for name in ("single.torrent", "calibre.torrent", "hybrid.torrent", "v2-only.torrent"):
            print(name, info_hash(os.path.join(HERE, name)))
    finally:
        shutil.rmtree(work)


if __name__ == "__main__":
    main()
