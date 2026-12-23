#!/usr/bin/env python3
"""Makes a folder like the one a tablet sync job fills, with made-up pages: remarkable.py <new folder>.

The same every time, so a test server that keeps its data finds nothing new. See "reMarkable" in docs/ARCHITECTURE.md.
"""
import hashlib
import json
import os
import struct
import sys
import time
import uuid
import zipfile
import zlib

root = sys.argv[1]
SPACE = uuid.UUID("5b0f6a3e-0000-4000-8000-000000000000")


def put(path, data):
    path = os.path.join(root, path)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data if isinstance(data, bytes) else data.encode())
    # Long since written.
    hour_ago = time.time() - 3600
    os.utime(path, (hour_ago, hour_ago))


def png(seed):
    """Wavy lines on a white page."""
    width, height = 1404, 1872
    rows = []
    for y in range(height):
        row = bytearray(b"\xff" * width)
        if 200 < y < 1500 and y % 90 < 6:
            for x in range(150, 1100 + seed * 40):
                if (x // 23 + y // 90 + seed) % 5:
                    row[x] = 30
        rows.append(b"\0" + bytes(row))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 0, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(b"".join(rows))) + chunk(b"IEND", b"")


documents, transcripts = [], {}


def notebook(path, texts):
    name = path.split("/")[-1]
    document = uuid.uuid5(SPACE, path)
    pages = [uuid.uuid5(document, str(i)) for i in range(len(texts))]
    file = os.path.join(root, "raw", name + ".rmdoc")
    os.makedirs(os.path.dirname(file), exist_ok=True)
    ink = {p: b"made-up strokes " + str(p).encode() for p in pages}
    with zipfile.ZipFile(file, "w", zipfile.ZIP_STORED) as z:
        def add(member, data):
            z.writestr(zipfile.ZipInfo(member, (2026, 12, 1, 8, 0, 0)), data)
        add(f"{document}.content", json.dumps({"cPages": {"pages": [{"id": str(p)} for p in pages]}}))
        for p in pages:
            add(f"{document}/{p}.rm", ink[p])
    records = []
    # Numbered by the names of their files, not by their order in the notebook.
    for n, p in enumerate(sorted(pages, key=str), 1):
        sha, text = hashlib.sha256(ink[p]).hexdigest(), texts[pages.index(p)]
        records.append({"page": n, "sha256": sha, "content_date": "2026-12-02", "strokes": 40})
        put(f"pages/{name}/page-{n:02}.png", png(n))
        if text:
            put(f"pages/{name}/page-{n:02}.md", text)
            transcripts[f"{name}#{n}"] = {"doc": name, "page": n, "status": "transcribed", "page_sha": sha, "transcribed_sha": sha, "content_date": "2026-12-02",
                                          "transcribed_at": "2026-12-02T09:00:00Z", "file": f"pages/{name}/page-{n:02}.md"}
    with open(file, "rb") as f:
        whole = hashlib.sha256(f.read()).hexdigest()
    documents.append({"id": name, "file": name + ".rmdoc", "sha256": whole, "path": path, "updated_at": "2026-12-02T08:00:00Z", "first_seen": "2026-12-01T08:00:00Z",
                      "pages": len(pages), "strokes": 40 * len(pages), "page_records": records})


notebook("Home/Allotment", ["# Spring\n\nBeans along the south fence, peas behind them.\n\n- [ ] Order bean poles\n- [x] Clear the shed\n", None])
notebook("Private/Diary", ["Nothing to see.\n"])
put("manifest.json", json.dumps({"documents": documents, "synced_at": "2026-12-02T09:00:00Z"}))
put("transcripts.json", json.dumps(transcripts))
put("last-run.json", json.dumps({"status": "ok", "at": "2026-12-02T09:00:00Z"}))
