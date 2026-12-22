"""Scanned PDF pages read from their images, on synthetic scans of fictional text."""
import json
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import time
import unicodedata

from hardening import DRIVER, ROOT, Lab

ENGLISH = ("Sediment builds the delta front each spring. The same pattern returns in later chapters and "
           "shapes how the coastline is read. Silence in letters becomes a form of resistance for the "
           "narrator, who keeps her own voice by withholding it.")
CHINESE = ("河口三角洲的沉積物每年春天在前緣堆積。研究者在第三章指出，同樣的模式在後來的章節反覆出現，"
           "並影響人們如何理解海岸線的變化。她認為，沉默在書信中成為一種抵抗的方式。")
MIXED = ("在 Varga 的研究中，silence 被視為一種 resistance。她引用 Hall 的說法：「the archive is never "
         "neutral」，並補充河口 delta 的比喻貫穿全書。")
LEFT_COLUMN = ("Every bend of the river records a flood. Farmers read the layers of silt as a calendar, and "
               "the oldest families still name the years after their floods.")
RIGHT_COLUMN = ("The second column begins here. Readers who follow the river upstream find that the archive "
                "of clay is older than any written record of the valley.")
AFTERWORD = "Afterword. The mill ledger was kept in the same drawer for ninety years."
SCANS = {
    "Scans/River Deltas.pdf": [{"columns": [ENGLISH]}, {"columns": [AFTERWORD], "hasTextLayer": True}],
    "Scans/河口研究.pdf": [{"columns": [CHINESE]}],
    "Scans/Mixed notes.pdf": [{"columns": [MIXED]}],
    "Scans/Two columns.pdf": [{"columns": [LEFT_COLUMN, RIGHT_COLUMN]}],
    "Scans/Cover only.pdf": [{"columns": []}],
}
# A font that draws "ti" and "tt" as one glyph can store it as an unrelated character.
SHOWN = ("Context engineering keeps continuity across long sessions.\n"
         "Optimization conditions are listed at https and in the GitHub archive.")
MISREAD = ("Context engineering keeps conXnuity across long sessions.\n"
           "OpYmizaYon condiYons are listed at h4ps and in the GitHub archive.")
NAMES = "The GitHub and JavaScript archives describe fictional rivers in detail."
LETTER_PAIRS = {"Slides/Lecture.pdf": [{"columns": [SHOWN], "misreadText": MISREAD},
                                       {"columns": [NAMES], "misreadText": NAMES}]}
# Measured minimums: Chinese is recognized less reliably than English.
MINIMUM_RECALL = {"Scans/River Deltas.pdf": 0.95, "Scans/河口研究.pdf": 0.85, "Scans/Mixed notes.pdf": 0.85,
                  "Scans/Two columns.pdf": 0.95}


def tokens(text):
    """Words of two or more letters and Han character pairs, the units search matches on."""
    result, word, previous_han = [], "", None
    for character in unicodedata.normalize("NFKC", text).lower() + " ":
        if "\u3400" <= character <= "\u9fff":
            if len(word) >= 2:
                result.append(word)
            word = ""
            if previous_han:
                result.append(previous_han + character)
            previous_han = character
            continue
        previous_han = None
        if character.isalnum():
            word += character
        else:
            if len(word) >= 2:
                result.append(word)
            word = ""
    return result


def recall_and_order(expected_text, recognized_text):
    expected, found = tokens(expected_text), tokens(recognized_text)
    available = {}
    for token in found:
        available[token] = available.get(token, 0) + 1
    shared = 0
    for token in expected:
        if available.get(token, 0):
            available[token] -= 1
            shared += 1
    found_pairs = set(zip(found, found[1:]))
    expected_pairs = list(zip(expected, expected[1:]))
    kept = sum(pair in found_pairs for pair in expected_pairs)
    return shared / max(len(expected), 1), kept / max(len(expected_pairs), 1)


def source_id(lab, path):
    return dict(lab.indexed_documents())[path]


def recognition(lab):
    subprocess.run([DRIVER, "write-scans", lab.library], env=lab.env, input=json.dumps(SCANS), text=True,
                   check=True, timeout=60)
    lab.driver("select")
    started = time.monotonic()
    assert lab.driver("scan-pages", timeout=600) == "5 5", "five files read, five scanned pages recognized"
    seconds = time.monotonic() - started
    assert lab.driver("scan-pages") == "0 0", "recognized pages are never read again"

    coverage = lab.search("delta")["coverage"]
    assert coverage["total_files"] == 5 and coverage["searchable_files"] == 4, coverage
    with sqlite3.connect(lab.profile / "library.sqlite") as db:
        warnings = dict(db.execute("select path, warning from documents where warning != ''"))
    assert warnings == {"Scans/Cover only.pdf": "No text found · check scan"}, warnings

    for path, expected in [("Scans/River Deltas.pdf", ENGLISH), ("Scans/河口研究.pdf", CHINESE),
                           ("Scans/Mixed notes.pdf", MIXED),
                           ("Scans/Two columns.pdf", LEFT_COLUMN + " " + RIGHT_COLUMN)]:
        passage = lab.invoke("read_passage", source_id=source_id(lab, path), page=1)
        assert passage["recognized_from_scan"] is True, passage
        recall, order = recall_and_order(expected, passage["text"])
        assert recall >= MINIMUM_RECALL[path], (path, recall)
        assert order >= MINIMUM_RECALL[path] - 0.1, (path, order)

    scanned_hit = lab.search("sediment delta front")["matches"][0]
    assert scanned_hit["recognized_from_scan"] is True and scanned_hit["pdf_page"] == 1, scanned_hit
    text_layer_hit = lab.search("mill ledger drawer")["matches"][0]
    assert "recognized_from_scan" not in text_layer_hit and text_layer_hit["pdf_page"] == 2, text_layer_hit
    assert lab.search("沉積物")["matches"][0]["recognized_from_scan"] is True

    deltas = source_id(lab, "Scans/River Deltas.pdf")
    quote = lab.invoke("verify_quote", source_id=deltas, text="Sediment builds the delta front each spring.")
    assert quote["match"] == "recognized" and quote["exact_match"] is False, quote
    assert quote["recognized_from_scan_pages"] == [1], quote
    assert lab.invoke("verify_quote", source_id=deltas, text="kept in the same drawer")["match"] == "exact"
    print(f"PASS: scanned pages recognized in English, Chinese, mixed and two columns, marked in results "
          f"({seconds:.0f} s for 5 pages, first run included)")


def upgrade_from_version_6(lab):
    with sqlite3.connect(lab.profile / "library.sqlite") as db:
        db.execute("alter table document_pages drop column recognized")
        db.execute("drop table pages_to_recognize")
        db.execute("drop table stem_search")
        db.execute("alter table documents drop column running_heads")
        db.execute("alter table documents drop column copying_restricted")
        db.execute("update documents set warning='1 pages without text' where path='Scans/Mixed notes.pdf'")
        db.execute("update documents set warning='No text found · check scan' where path='Scans/Cover only.pdf'")
        db.execute("pragma user_version=6")
    lab.driver("open")
    with sqlite3.connect(lab.profile / "library.sqlite") as db:
        assert db.execute("pragma user_version").fetchone()[0] == 11
        rereads = {path for (path,) in db.execute("select path from documents where file_identity='' and sha256=''")}
    assert rereads == {"Scans/Mixed notes.pdf", "Scans/Cover only.pdf"}, rereads
    assert lab.driver("scan-pages", timeout=300) == "2 2"
    assert lab.search("resistance")["matches"], "the upgraded file is searchable again"
    print("PASS: an index from version 6 is upgraded in place and its scanned files are read again")


def letter_pairs(lab):
    subprocess.run([DRIVER, "write-scans", lab.library], env=lab.env, input=json.dumps(LETTER_PAIRS), text=True,
                   check=True, timeout=60)
    lab.driver("select")
    assert lab.driver("scan-pages", timeout=300) == "1 2", "both pages with odd letters are checked"
    lecture = source_id(lab, "Slides/Lecture.pdf")
    corrected = lab.invoke("read_passage", source_id=lecture, page=1)
    assert corrected["text"] == SHOWN and corrected["recognized_from_scan"] is True, corrected
    names = lab.invoke("read_passage", source_id=lecture, page=2)
    assert names["text"] == NAMES and "recognized_from_scan" not in names, names
    assert lab.search("continuity optimization")["matches"][0]["pdf_page"] == 1
    quote = lab.invoke("verify_quote", source_id=lecture, text="keeps continuity across long sessions")
    assert quote["match"] == "recognized", quote
    with sqlite3.connect(lab.profile / "library.sqlite") as db:
        assert not db.execute("select count(*) from documents where warning != ''").fetchone()[0]

    with sqlite3.connect(lab.profile / "library.sqlite") as db:
        db.execute("""update text_search set body=? where rowid=
                      (select text_id from document_pages where source_id=? and page=1)""", (MISREAD, lecture))
        db.execute("update document_pages set recognized=0")
        db.execute("drop table stem_search")
        db.execute("alter table documents drop column running_heads")
        db.execute("alter table documents drop column copying_restricted")
        db.execute("pragma user_version=7")
    lab.driver("open")
    with sqlite3.connect(lab.profile / "library.sqlite") as db:
        assert db.execute("pragma user_version").fetchone()[0] == 11
        waiting = {page for (page,) in db.execute("select page from pages_to_recognize")}
    assert waiting == {1, 2}, waiting
    with sqlite3.connect(lab.profile / "library.sqlite") as db:
        db.execute("insert or replace into state values('pagesReadEarlier', '5')")
    assert lab.driver("scan-pages", timeout=300) == "0 7", "a paused round counts the pages it already read"
    with sqlite3.connect(lab.profile / "library.sqlite") as db:
        assert db.execute("select value from state where key='pagesReadEarlier'").fetchone()[0] == "0"
    assert lab.invoke("read_passage", source_id=lecture, page=1)["text"] == SHOWN
    print("PASS: letters a font stored wrongly are corrected from the page image, names are kept, "
          "an index from version 7 checks its pages, and a paused count resumes")


def main():
    with tempfile.TemporaryDirectory(dir=ROOT / ".build") as directory:
        lab = Lab(Path(directory) / "scans")
        recognition(lab)
        upgrade_from_version_6(lab)
        letter_pairs(Lab(Path(directory) / "slides"))


if __name__ == "__main__":
    main()
