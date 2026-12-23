"""P03 search speed on a large synthetic library, filled straight into a disposable index."""
from itertools import accumulate
from pathlib import Path
import json
import random
import sqlite3
import subprocess
import tempfile
import time

from hardening import ROOT, SERVER, Lab

BOOKS = 100
PAGES_PER_BOOK = 300
SLOWEST_ALLOWED_MS = 1000
COMMON_WORDS = ["history", "theory", "social", "political", "culture", "evidence"]


def synthetic_paragraphs():
    """Word frequencies fall off as in real prose, so common words appear on most pages."""
    chooser = random.Random(4)
    syllables = ["ba", "con", "di", "ter", "mo", "ra", "li", "ven", "sta", "pro", "ne", "gu", "tor", "mi", "sel"]
    vocabulary = COMMON_WORDS + list(dict.fromkeys(
        "".join(chooser.choices(syllables, k=chooser.randint(2, 4))) for _ in range(30000)))
    frequencies = list(accumulate(1 / (rank + 8) for rank in range(len(vocabulary))))
    return [" ".join(chooser.choices(vocabulary, cum_weights=frequencies, k=175)) for _ in range(4000)]


def fill_index(lab):
    """Returns the open connection: closing the last writer would remove the WAL file the helper needs."""
    for book in range(BOOKS):
        lab.library.mkdir(parents=True, exist_ok=True)
        (lab.library / f"book {book:03}.txt").write_text(f"Fictional opening of volume {book}.")
    lab.choose_and_scan()
    chooser = random.Random(7)
    paragraphs = synthetic_paragraphs()
    index = sqlite3.connect(lab.profile / "library.sqlite")
    text_id = 1_000_000
    for (source_id,) in index.execute("select source_id from documents order by path").fetchall():
        texts = [(text_id + page, " ".join(chooser.choices(paragraphs, k=2))) for page in range(PAGES_PER_BOOK)]
        text_id += PAGES_PER_BOOK
        index.executemany("insert into page_texts values(?,?,1)", [(row[0], f"synthetic {row[0]}") for row in texts])
        index.executemany("insert into text_search(rowid,body,title_keywords,folded_body,folded_title) "
                          "values(?,?,'','','')", texts)
        index.executemany("insert into stem_search(rowid,body,title_keywords) values(?,?,'')", texts)
        index.executemany("insert into document_pages(source_id,page,text_id) values(?,?,?)",
                          [(source_id, page + 2, row[0]) for page, row in enumerate(texts)])
    index.commit()
    index.execute("pragma wal_checkpoint(truncate)").fetchall()
    return index


def main():
    common = " ".join(COMMON_WORDS[:3])
    searches = {
        "common word": dict(query="history"),
        "three common words": dict(query=common),
        "folder filter": dict(query=common, folder="book 00"),
        "author filter": dict(query=common, author="book 00"),
    }
    with tempfile.TemporaryDirectory(dir=ROOT / ".build", prefix="speed ") as workspace:
        lab = Lab(Path(workspace) / "lab")
        index = fill_index(lab)
        helper = subprocess.Popen([SERVER], env=lab.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        slow = []
        for name, arguments in searches.items():
            request = dict(jsonrpc="2.0", id=1, method="tools/call",
                           params=dict(name="search_library", arguments=arguments))
            durations = []
            for _ in range(2):
                started = time.perf_counter()
                helper.stdin.write(json.dumps(request) + "\n")
                helper.stdin.flush()
                result = json.loads(helper.stdout.readline())["result"]
                durations.append((time.perf_counter() - started) * 1000)
                assert not result["isError"] and json.loads(result["content"][0]["text"])["matches"], result
            print(f"  {name}: {max(durations):.0f} ms")
            if max(durations) > SLOWEST_ALLOWED_MS:
                slow.append(name)
        helper.stdin.close()
        helper.wait(timeout=10)
        index.close()
    assert not slow, f"slower than {SLOWEST_ALLOWED_MS} ms on {BOOKS * PAGES_PER_BOOK} pages: {slow}"
    print(f"PASS: every search of {BOOKS * PAGES_PER_BOOK} pages answers within {SLOWEST_ALLOWED_MS} ms")


if __name__ == "__main__":
    main()
