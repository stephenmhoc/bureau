#!/usr/bin/env python3
"""Makes the folder a tablet sync job would fill, from a made-up tablet: remarkable.py <new folder>.

It goes through what that job does, run by run, and leaves what that leaves: namesakes whose files overwrite each other's,
folders for the slashes in a name, and pages whose text went when their notebook changed. See "reMarkable" in
docs/ARCHITECTURE.md. The same every time but for the dates, which are of the last days: a test server that
keeps its data finds nothing new.
"""
import datetime
import hashlib
import json
import os
import shutil
import struct
import sys
import time
import uuid
import zipfile
import zlib

SPACE = uuid.UUID("5b0f6a3e-0000-4000-8000-000000000000")
WIDTH, HEIGHT = 2106, 2868


def sha(data):
    return hashlib.sha256(data).hexdigest()


class Notebook:
    def __init__(self, path, inks, name=None, old=False):
        self.path, self.name, self.old = path, name or path.split("/")[-1], old
        self.id = uuid.uuid5(SPACE, path)
        self.pages = [[str(uuid.uuid5(self.id, str(i))), ink] for i, ink in enumerate(inks)]

    def members(self):
        ids = [p for p, _ in self.pages]
        content = {"pages": ids} if self.old else {"cPages": {"pages": [{"id": p} for p in ids]}}
        out = {f"{self.id}.content": json.dumps(content).encode(), f"{self.id}.metadata": json.dumps({"visibleName": self.name}).encode()}
        out.update({f"{self.id}/{p}.rm": f"strokes {p} {ink}".encode() for p, ink in self.pages if ink is not None})
        return out

    def drawn(self):
        """In the order of the pictures."""
        pages = [p for p in self.pages if p[1] is not None]
        return pages if self.old else sorted(pages)


def png(ink):
    """A wavy line for every word."""
    rows = [bytearray(b"\xff" * (WIDTH * 3)) for _ in range(HEIGHT)]
    for word in ink.split():
        seed = hashlib.sha256(word.encode()).digest()
        for i in range(0, 24, 2):
            x, y = 60 + seed[i] * 7, 100 + seed[i + 1] * 10
            for r in range(y, y + 8):
                rows[r][x * 3:(x + 150) * 3] = bytes(450)

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", WIDTH, HEIGHT, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(b"".join(b"\0" + bytes(r) for r in rows))) + chunk(b"IEND", b""))


class Job:
    def __init__(self, root):
        self.root, self.documents, self.transcripts, self.raw = root, {}, {}, {}
        # Long since written, and each thing after the last.
        self.time = int(time.time()) - 86400

    def put(self, path, data):
        path = os.path.join(self.root, path)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as f:
            f.write(data if isinstance(data, bytes) else data.encode())
        self.time += 1
        os.utime(path, (self.time, self.time))

    def archive(self, notebook, path):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as z:
            for name, data in notebook.members().items():
                z.writestr(zipfile.ZipInfo(name, (2026, 12, 1, 8, 0, 0)), data)

    def sync(self, notebooks, day):
        bases = [n.path.split("/")[-1] for n in notebooks]
        now, strokes = {}, {}
        for n in sorted(notebooks, key=lambda n: n.path):
            base = n.path.split("/")[-1]
            job = base if bases.count(base) == 1 else n.path.replace("/", "__")
            digest = hashlib.sha256()
            for name, data in sorted(n.members().items()):
                digest.update(name.encode() + hashlib.sha256(data).digest())
            old = self.documents.get(job)
            if old and old["sha256"] == digest.hexdigest():
                now[job] = old
                continue
            self.archive(n, os.path.join(self.root, "raw", base + ".rmdoc"))
            self.raw[base] = n
            shutil.rmtree(os.path.join(self.root, "pages", job), ignore_errors=True)
            for i, (_, ink) in enumerate(n.drawn(), 1):
                self.put(f"pages/{job}/page-{i:02d}.png", png(ink))
            strokes[job] = [len(ink.split()) for _, ink in n.drawn()]
            now[job] = {"id": job, "file": base + ".rmdoc", "sha256": digest.hexdigest(), "path": n.path, "updated_at": f"{day}T09:00:00+00:00",
                        "first_seen": old["first_seen"] if old else f"{day}T09:00:00+00:00", "pages": len(n.drawn()), "strokes": sum(strokes[job])}
        for job, d in now.items():
            was = {r["page"]: r for r in self.documents.get(job, {}).get("page_records", [])}
            records = []
            # Of whichever notebook's file is there.
            for i, (_, data) in enumerate(sorted((k, v) for k, v in self.raw[d["file"][:-6]].members().items() if k.endswith(".rm")), 1):
                r, old = {"page": i, "sha256": sha(data)}, was.get(i)
                if old and old["sha256"] == r["sha256"]:
                    r["content_date"] = old["content_date"]
                    if "strokes" in old:
                        r["strokes"] = old["strokes"]
                else:
                    r["content_date"] = day
                if i <= len(strokes.get(job, [])):
                    r["strokes"] = strokes[job][i - 1]
                records.append(r)
            d["page_records"] = records
        self.documents = now
        self.put("manifest.json", json.dumps({"documents": list(now.values()), "synced_at": f"{day}T09:00:00+00:00"}))
        self.put("last-run.json", json.dumps({"status": "ok", "at": f"{day}T09:00:00+00:00"}))

    def transcribe(self, texts, notebooks):
        """texts: what each ink says. One that isn't there hasn't been read yet."""
        paths = {n.path: n for n in notebooks}
        for job, d in self.documents.items():
            drawn = paths[d["path"]].drawn()
            for r in d["page_records"]:
                key = f"{job}#{r['page']}"
                if self.transcripts.get(key, {}).get("transcribed_sha") == r["sha256"] or r["page"] > len(drawn) or drawn[r["page"] - 1][1] not in texts:
                    continue
                file = f"pages/{job}/page-{r['page']:02d}.md"
                self.put(file, texts[drawn[r["page"] - 1][1]].strip() + "\n")
                self.transcripts[key] = {"doc": job, "page": r["page"], "status": "transcribed", "page_sha": r["sha256"], "transcribed_sha": r["sha256"],
                                         "content_date": r["content_date"], "transcribed_at": f"{r['content_date']}T10:00:00+00:00", "file": file}
        self.put("transcripts.json", json.dumps(self.transcripts))


TEXTS = {
    "beans peas": "# Spring\n\nBeans along the south fence, peas behind them.\n\n- [ ] Order bean poles\n- [x] Clear the shed\n",
    "secret": "Nothing to see.\n", "home day": "At home on the 26th.\n", "work day": "At work on the 26th.\n",
    "shelf": "A shelf over the bench.\n", "hooks": "Hooks for the spades.\n", "hooks rail": "Hooks for the spades, on a rail.\n", "oldest": "The first page.\n", "older": "The second page.\n",
}


def tablet():
    return [Notebook("Home/Allotment", ["beans peas", "unread"]), Notebook("Private/Diary", ["secret"]), Notebook("Go further", ["guide"]),
            Notebook("Home/10/26", ["home day"], "10/26"), Notebook("Work/10/26", ["work day"], "10/26"),
            Notebook("Home/Shed", ["shelf", "hooks"]), Notebook("Home/Ledger", ["oldest", "older"], old=True)]


def runs(job):
    first, second = (str(datetime.date.today() - datetime.timedelta(days=n)) for n in (3, 2))
    notebooks = tablet()
    job.sync(notebooks, first)
    job.transcribe(TEXTS, notebooks)
    # Written on, so the text of its other page goes, and isn't read again.
    notebooks[5].pages[1][1] = "hooks rail"
    job.sync(notebooks, second)
    job.transcribe(TEXTS, notebooks)


if __name__ == "__main__":
    runs(Job(sys.argv[1]))
