"""P03 search and evidence behavior on synthetic PDFs: duplicates, upgrades and result quality."""
from pathlib import Path
import json
import os
import sqlite3
import tempfile

import subprocess
import unicodedata

from hardening import DRIVER, ROOT, Lab, mark_as_version, read_index, write_pdf

BOOK = ["Fictional front matter of the lamp study.",
        "The lamp of the sanctuary burns through the night watch.",
        "A closing note on oil and wick."]


# Every page carries the atlas title, as a book's running head does; only page 3 mentions silence.
ATLAS = [f"Atlas of Silent Rivers\n{text}\nPage {number}" for number, text in enumerate(
    ["Fictional notes on the delta.", "Farmers read the silt.", "The silent valley floods each spring.",
     "A ledger of mill wheels.", "Clay older than any record.", "Closing thoughts on bridges."], start=1)]


def query_count(lab, sql):
    with read_index(lab) as db:
        return db.execute(sql).fetchone()[0]


def duplicate_texts(lab):
    write_pdf(lab.library / "01 Books/Lamp Study.pdf", BOOK)
    (lab.library / "Copies").mkdir(parents=True)
    (lab.library / "Copies/Lamp Study copy.pdf").write_bytes(
        (lab.library / "01 Books/Lamp Study.pdf").read_bytes())
    write_pdf(lab.library / "02 Resaved/Lamp Study resaved.pdf", BOOK, catalog="/Lang (en-GB)")
    write_pdf(lab.library / "03 Chapters/Lamp chapter.pdf", [BOOK[1]])
    for i in range(6):
        write_pdf(lab.library / f"04 Others/Other {i}.pdf", [f"Fictional other work {i} mentions a lamp once."])
    lab.driver("select")
    # Ten PDFs, one byte-identical copy skipped before parsing.
    assert lab.driver("scan") == "9"
    assert query_count(lab, "select count(*) from documents") == 10
    assert query_count(lab, "select count(*) from page_texts") == 3 + 6, "identical page texts stored once"
    result = lab.search("lamp sanctuary")
    assert len(result["matches"]) == 1, result
    hit = result["matches"][0]
    assert hit["filename"] == "Lamp Study.pdf" and hit["pdf_page"] == 2
    elsewhere = hit["same_text_elsewhere"]
    assert elsewhere["count"] == 3 and elsewhere["filenames"] == [
        "Lamp Study copy.pdf", "Lamp Study resaved.pdf", "Lamp chapter.pdf"], elsewhere
    names = [match["filename"] for match in lab.search("lamp")["matches"]]
    assert len(names) == 6 and len(set(names)) == 6, names
    chapter = lab.search("chapter")["matches"][0]
    assert chapter["filename"] == "Lamp chapter.pdf"
    assert lab.invoke("read_passage", source_id=chapter["source_id"], page=1)["text"] == BOOK[1]
    assert lab.check_quote(source_id=chapter["source_id"], text="night watch")["pdf_pages"] == [1]
    original = lab.library / "01 Books/Lamp Study.pdf"
    os.chmod(original, 0)
    try:
        fallback = lab.search("lamp sanctuary")
        assert fallback["matches"][0]["filename"] in {
            "Lamp Study copy.pdf", "Lamp Study resaved.pdf", "Lamp chapter.pdf"}, fallback
        assert "unavailable_hits" not in fallback
    finally:
        os.chmod(original, 0o644)
    for name in ["Copies/Lamp Study copy.pdf", "03 Chapters/Lamp chapter.pdf"]:
        (lab.library / name).unlink()
    lab.driver("scan")
    assert lab.search("lamp sanctuary")["matches"][0]["same_text_elsewhere"]["count"] == 1
    for name in ["01 Books/Lamp Study.pdf", "02 Resaved/Lamp Study resaved.pdf"]:
        (lab.library / name).unlink()
    lab.driver("scan")
    assert not lab.search("sanctuary")["matches"]
    assert query_count(lab, "select count(*) from page_texts") == 6
    assert query_count(lab, "select count(*) from document_pages where text_id not in (select id from page_texts)") == 0
    print("PASS: duplicates parsed and stored once, cited once with other locations, fallback copy, cleanup")


def many_copies(lab):
    # Unique filler words; a digit between lowercase letters would look like a misread letter pair.
    filler = " ".join(f"word{j}-{j * 7919 % 10007}" for j in range(180))
    pages = [f"Fictional scale page {i} about vineyard terraces {i * 37}. {filler} {i}" for i in range(40)]
    write_pdf(lab.library / "Master/Vineyard.pdf", pages)
    lab.choose_and_scan()
    single_copy_bytes = (lab.profile / "library.sqlite").stat().st_size
    for i in range(30):
        write_pdf(lab.library / f"Copies {i % 5}/Vineyard {i}.pdf", pages, catalog=f"/Lang (x-{i})")
    lab.driver("scan")
    assert query_count(lab, "select count(*) from documents") == 31
    assert query_count(lab, "select count(*) from page_texts") == 40
    with sqlite3.connect(lab.profile / "library.sqlite") as db:
        db.execute("pragma wal_checkpoint(TRUNCATE)")
    many_copies_bytes = (lab.profile / "library.sqlite").stat().st_size
    assert many_copies_bytes < single_copy_bytes * 3, (single_copy_bytes, many_copies_bytes)
    cited_files = {match["filename"] for match in lab.search("vineyard terraces")["matches"]}
    assert len(lab.search("vineyard terraces")["matches"]) == 6
    print(f"PASS: 31 copies of a 40-page work keep 40 texts; index {single_copy_bytes // 1024} KB to {many_copies_bytes // 1024} KB;"
          f" results name {len(cited_files)} file(s) for 6 distinct pages")


def pilot_upgrade(lab):
    write_pdf(lab.library / "A/Upgrade.pdf", ["Fictional upgrade passage."])
    lab.profile.mkdir(mode=0o700)
    root = lab.library.resolve()
    with sqlite3.connect(lab.profile / "library.sqlite") as db:
        db.executescript("""
            CREATE TABLE state (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE docs(id TEXT UNIQUE NOT NULL, path TEXT PRIMARY KEY, stamp TEXT NOT NULL,
                title TEXT, pages INTEGER, issue TEXT, digest TEXT);
            CREATE VIRTUAL TABLE passages USING fts5(body, title, source, page UNINDEXED);
        """)
        folder_info = os.lstat(root)
        db.executemany("insert into state values(?,?)",
                       [("root", str(root)), ("identity", f"{folder_info.st_dev}:{folder_info.st_ino}")])
    message = lab.invoke("search_library", True, query="upgrade")
    assert "Open Smart Researcher" in message, message
    lab.driver("open")
    assert json.loads((lab.profile / "settings.json").read_text())["path"] == str(root)
    assert lab.driver("scan") == "1"
    assert len(lab.search("upgrade")["matches"]) == 1
    assert query_count(lab, "pragma user_version") == 15
    print("PASS: pilot 0.2 index upgraded by rebuilding for the same folder; helper waits for the app")


def scripture_index_upgrade(lab):
    write_unicode_pdfs(lab, {"Upgrade notes.pdf": ["A fictional note on Isa 40:29 for the upgrade."]})
    lab.profile.mkdir(mode=0o700)
    root = lab.library.resolve()
    folder_info = os.lstat(root)
    with sqlite3.connect(lab.profile / "library.sqlite") as db:
        db.executescript("""
            CREATE TABLE state(key TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE scripture_citations(text_id INTEGER NOT NULL, book INTEGER NOT NULL,
                first_verse INTEGER NOT NULL, last_verse INTEGER NOT NULL, cited_as TEXT NOT NULL);
            INSERT INTO scripture_citations VALUES(1, 23, 40029, 40029, 'Isa 40:29');
            PRAGMA user_version=5;
        """)
        db.executemany("insert into state values(?,?)",
                       [("root", str(root)), ("identity", f"{folder_info.st_dev}:{folder_info.st_ino}")])
    lab.driver("open")
    lab.driver("scan")
    assert lab.search("Isa 40:29")["reference_filter"] == ["Isaiah 40:29"], "Bible search stays on after upgrade"
    lab.driver("repair")
    lab.driver("scan")
    assert lab.search("Isa 40:29")["reference_filter"] == ["Isaiah 40:29"], "and after reading all files again"
    lab.driver("bible-off")
    lab.driver("repair")
    lab.driver("scan")
    assert "reference_filter" not in lab.search("Isa 40:29"), "a switched-off pack stays off"
    print("PASS: an index with Scripture citations keeps Bible search on through upgrade and rebuild")


def write_unicode_pdfs(lab, specification, authors=None, titles=None):
    documents = {path: {"pages": pages, "author": (authors or {}).get(path), "title": (titles or {}).get(path)}
                 for path, pages in specification.items()}
    subprocess.run([DRIVER, "write", lab.library], input=json.dumps(documents), text=True,
                   env=lab.env, check=True)


def quote_matching(lab):
    write_unicode_pdfs(lab, {"Quotes.pdf": [
        "The prophet said, \u201cThey shall mount up with wings as eagles.\u201d \u2014 a bold figure.\n"
        "The renewal is described as a recipro-\ncal act in this fictional reading.",
        "Hebrew: \u05d1\u05b0\u05bc\u05e8\u05b5\u05d0\u05e9\u05b4\u05c1\u05d9\u05ea here.\n"
        "Greek: \u1f10\u03bd \u1f00\u03c1\u03c7\u1fc7 \u1f26\u03bd \u1f41 \u03bb\u03cc\u03b3\u03bf\u03c2 here.",
        "A repeated refrain.\nA repeated refrain."]})
    lab.choose_and_scan()
    source_id = lab.source_ids("prophet")[0]

    def check(quote):
        return lab.check_quote(source_id=source_id, text=quote)

    exact = check("\u201cThey shall mount up with wings as eagles.\u201d")
    assert exact["match"] == "exact" and exact["exact_match"] and exact["pdf_pages"] == [1], exact
    assert exact["occurrences"][0]["text_before"].endswith("said, ")
    expectations = [
        ('"They shall mount up with wings as eagles."', ["quotation marks, dashes, ligatures or spacing"],
         "\u201cThey shall mount up with wings as eagles.\u201d", 1),
        ("a reciprocal act", ["hyphens or line-break hyphenation"], "a recipro-\ncal act", 1),
        ("the renewal", ["letter case"], "The renewal", 1),
        ("\u05d1\u05e8\u05d0\u05e9\u05d9\u05ea", ["diacritics or vowel points"],
         "\u05d1\u05b0\u05bc\u05e8\u05b5\u05d0\u05e9\u05b4\u05c1\u05d9\u05ea", 2),
        ("\u03b5\u03bd \u03b1\u03c1\u03c7\u03b7", ["diacritics or vowel points"],
         "\u1f10\u03bd \u1f00\u03c1\u03c7\u1fc7", 2),
    ]
    for quote, differences, verbatim, page in expectations:
        result = check(quote)
        assert result["match"] == "normalized" and not result["exact_match"], (quote, result)
        assert result["ignored_differences"] == differences, (quote, result["ignored_differences"])
        returned = unicodedata.normalize("NFC", result["occurrences"][0]["pdf_text"])
        assert returned == unicodedata.normalize("NFC", verbatim) and result["pdf_pages"] == [page], result
    repeated = check("A repeated refrain.")
    assert repeated["pdf_pages"] == [3] and len(repeated["occurrences"]) == 2
    for absent in ["They shall mount up with wings as hawks", "an act reciprocal"]:
        assert check(absent)["match"] == "none" and not check(absent)["occurrences"]
    print("PASS: quotes match exactly or after named normalizations, returning verbatim PDF text and context")


def scripture_references(lab):
    write_unicode_pdfs(lab, {
        "Renewal study.pdf": [
            "Fictional study of the promise in Isa 40:29\u201330 and its reuse.",
            "A fictional note on Is. 40.29 with a glance at Mark 4:12; 4:20.",
            "Fictional discussion of the whole of Isaiah 40 and its comfort.",
        ],
        "Covenant notes.pdf": [
            "Fictional remarks on Gen 15:1-6 and 1 Cor 13:4.",
            "\u5c0f\u8aaa\u5f0f\u8a3b\u91cb\uff1a\u4ee5\u8cfd\u4e9e\u66f840:29\uff0c\u53c8\u53c3\u8cfd 40:30\u3002",
        ],
        "Distractors.pdf": [
            "This is 3.5 times longer. Job 7 of the batch. Mark the page. Isaac 40:29 is no book.",
            "\u5f9e\u5b78\u751f\u591a3.5\u500d\u7684\u865f\u78bc\u3002",
            "Fictional reading of Isa 7:14 only.",
        ],
        "Older commentary.pdf": [
            "A fictional older note on Isa. xl. 29, then Dan. ix. 24-27 and Ps. CX, 1.",
            "Am I 30 already? Job v. Smith. Mark iv in the margin. Isa. mm. 9 is no chapter.",
        ],
    })
    lab.choose_and_scan()

    def cited(query, **arguments):
        search = lab.search(query, **arguments)
        return search, sorted((match["filename"], match["pdf_page"]) for match in search["matches"])

    assert query_count(lab, "select count(*) from subject_citations where pack='bible'") == 0, "off by default"
    assert "reference_filter" not in lab.search("Job 7"), "a general library reads book names as words"
    refusal = lab.invoke("search_library", True, query="promise", reference="Isa 40:29")
    assert "Bible verses search is off" in refusal and "(SR-503)" in refusal, refusal
    lab.driver("bible-on")

    search, pages = cited("Isa 40:29")
    assert search["reference_filter"] == ["Isaiah 40:29"], search
    assert pages == [("Covenant notes.pdf", 2), ("Older commentary.pdf", 1), ("Renewal study.pdf", 1),
                     ("Renewal study.pdf", 2), ("Renewal study.pdf", 3)], pages
    first = search["matches"][0]
    assert first["pdf_page"] != 3, "a verse citation outranks a whole-chapter mention"
    assert any("40:29" in form or "40.29" in form for form in first["cites_as"]), first
    for query in ["Isaiah 40:29", "isa. 40:29", "\u4ee5\u8cfd\u4e9e\u66f8 40:29", "\u8cfd40:29"]:
        assert cited(query)[1] == pages, query
    assert cited("Isaiah 40:30-31")[1] == [("Covenant notes.pdf", 2), ("Renewal study.pdf", 1),
                                         ("Renewal study.pdf", 3)]
    assert cited("isa 40")[1] == pages
    assert cited("Isa 7")[1] == [("Distractors.pdf", 3)]
    assert cited("Mark 4:20")[1] == [("Renewal study.pdf", 2)], "a continued citation keeps its book"
    assert cited("1 Corinthians 13")[1] == [("Covenant notes.pdf", 1)]
    assert cited("Genesis 15:6")[1] == [("Covenant notes.pdf", 1)]
    older = [("Older commentary.pdf", 1)]
    assert cited("Daniel 9:25")[1] == older and cited("Psalm 110:1")[1] == older, "Roman-numeral chapters"
    assert cited("Isa xl 29")[1] == pages and cited("isa. XL. 29")[1] == pages, "Roman numerals in a search"
    for query in ["Amos 1:30", "Job 5", "Mark 4"]:
        assert ("Older commentary.pdf", 2) not in cited(query)[1], query
    assert cited("Isa 40:29 promise")[1] == [("Renewal study.pdf", 1)], "keywords narrow a reference"
    assert cited("Isa 40:29", folder="Covenant")[1] == [("Covenant notes.pdf", 2)]
    for query in ["Job 7:1", "Titus 3:5", "Mark 1:1", "Isaiah 9:6", "Exodus 3:14"]:
        assert cited(query)[1] == [], query
    assert cited("lament", reference="Isa 40:29")[1] == []
    lab.driver("bible-off")
    assert query_count(lab, "select count(*) from subject_citations where pack='bible'") == 0
    assert "reference_filter" not in lab.search("Isa 40:29")
    print("PASS: Bible pack off by default; when on, references normalized across abbreviations, ranges,"
          " Roman-numeral chapters and Chinese, distractors ignored; off again forgets its citations")


def references_in_questions(lab):
    write_unicode_pdfs(lab, {
        "Letters.pdf": ["A fictional note on 1 John 4:8.", "A fictional note on John 4:8.",
                        "A fictional note on 1 Corinthians 13:2."],
        "What Is 1 Corinthians 7.pdf": ["An invented reading of 1 Corinthians 7:1."],
        "Plain.pdf": ["Another invented reading of 1 Corinthians 7:1."],
    })
    lab.choose_and_scan()
    for question, short in [("What is 1 John 4:8?", "1 John 4:8"), ("What is 1 Corinthians 13?", "1 Corinthians 13")]:
        assert lab.search(question) == lab.search(short) and "reference_filter" not in lab.search(question), \
            "a switched-off pack stays off"
    lab.driver("bible-on")

    def cited(query, **arguments):
        search = lab.search(query, **arguments)
        return search.get("reference_filter"), sorted((match["filename"], match["pdf_page"]) for match in search["matches"])

    for question, short, page in [("What is 1 John 4:8?", "1 John 4:8", 1), ("What is John 4:8?", "John 4:8", 2),
                                  ("What is 1 Corinthians 13?", "1 Corinthians 13", 3),
                                  ("Can you explain what 1 Cor 13:2 is?", "1 Cor 13:2", 3)]:
        assert cited(question) == cited(short) and cited(short)[1] == [("Letters.pdf", page)], (question, cited(question))
        assert lab.search(question) == lab.search(short), question
    assert cited("What is an invented reading?", reference="1 Cor 7:1") == cited("an invented reading", reference="1 Cor 7:1")
    # The title keeps its first words, and its reference is still read as one.
    assert cited("What is 1 Corinthians 7?") == (["1 Corinthians 7"], [("What Is 1 Corinthians 7.pdf", 1)]), \
        cited("What is 1 Corinthians 7?")
    assert len(cited("What is 1 Corinthians 7?", folder="Plain")[1]) == 1, "the title is outside the filter"
    print("PASS: a question about a reference finds the same pages as the reference alone, also when a title asks it")


def identifiers(lab):
    write_unicode_pdfs(lab, {
        "Cited works.pdf": [
            "Fictional bibliography: see https://doi.org/10.5555/Fict.2024.07 (accessed).",
            "Fictional reprint, ISBN 0-306-40615-2.",
        ],
        "Catalogue.pdf": ["Fictional catalogue entry ISBN-13: 978-0-306-40615-7; doi:10.5555/other-(x)1."],
        "Distractors.pdf": ["Call 0306406152 or quote 9780306406157 and 10.5555 for the fictional order."],
    })
    lab.choose_and_scan()

    def cited(query, **arguments):
        search = lab.search(query, **arguments)
        return search, sorted((match["filename"], match["pdf_page"]) for match in search["matches"])

    search, pages = cited("10.5555/fict.2024.07")
    assert search["reference_filter"] == ["DOI 10.5555/fict.2024.07"] and pages == [("Cited works.pdf", 1)], search
    assert cited("doi:10.5555/FICT.2024.07")[1] == pages, "DOI case and prefix ignored"
    assert cited("https://doi.org/10.5555/other-(x)1")[1] == [("Catalogue.pdf", 1)], "paired brackets kept"
    both = [("Catalogue.pdf", 1), ("Cited works.pdf", 2)]
    assert cited("9780306406157")[1] == both, "ISBN-10 and ISBN-13 spellings match"
    assert cited("ISBN 0306406152")[1] == both
    assert cited("fictional", reference="978-0-306-40615-7")[1] == both
    assert cited("9780306406158")[1] == [], "a bad check digit stays a keyword"
    assert "reference_filter" not in lab.search("fictional 1990 1991 1992"), "years stay keywords"
    assert cited("ISBN 0 306 40615 2")[1] == both, "a labelled ISBN may have spaces"
    refusal = lab.invoke("search_library", True, query="fictional", reference="not a reference")
    assert "Unrecognized reference" in refusal and "DOI and ISBN" in refusal and "Bible" not in refusal, refusal
    print("PASS: DOI and ISBN found after normalizing case, links and ISBN-10; unlabelled numbers ignored")


def filters_and_phrases(lab):
    pages = {f"Survey {index:02}.pdf": [f"Fictional survey page about lament number {index}."] for index in range(9)}
    pages["Lament commentary.pdf"] = ["The fictional lament of the city falls silent.",
                                      "A silent city, fictional, and never a lament."]
    pages["Collected essays.pdf"] = ["A fictional essay on lament by a guest contributor."]
    write_unicode_pdfs(lab, pages, authors={"Lament commentary.pdf": "Zo\u00eb Fict\u00edcia",
                                            "Collected essays.pdf": "Imaginary Editor"})
    lab.choose_and_scan()

    broad = lab.search("lament")
    assert len(broad["matches"]) == 6 and broad["matching_books"] == 11, broad
    narrow = lab.search("lament", author="zoe ficticia")
    assert [match["filename"] for match in narrow["matches"]] == ["Lament commentary.pdf"] * 2, narrow
    assert narrow["matching_books"] == 1 and narrow["matches"][0]["matching_pages"] == 2, narrow
    assert narrow["matches"][0]["unverified_author"] == "Zo\u00eb Fict\u00edcia"
    by_filename = lab.search("lament", author="Collected")
    assert [match["filename"] for match in by_filename["matches"]] == ["Collected essays.pdf"]
    assert lab.search("Ficticia")["matches"], "author metadata is searchable as a keyword"
    assert not lab.search("lament", author="Nobody Known")["matches"]

    phrase = lab.search('"city falls silent"')
    assert [(match["filename"], match["pdf_page"]) for match in phrase["matches"]] == [("Lament commentary.pdf", 1)]
    assert len(lab.search("city silent")["matches"]) == 2
    assert not lab.search('\u201csilent city falls\u201d')["matches"], "word order matters inside quotes"

    by_reference = lab.search("lament", reference="10.5555/none")
    assert by_reference["matches"] == [] and by_reference["reference_filter"] == ["DOI 10.5555/none"]
    print("PASS: author filter on unverified metadata, title or filename; exact phrases; book totals; reference filter")


def folded_scripts(lab):
    write_unicode_pdfs(lab, {
        "詩歌研究.pdf": ["本章討論都市詩歌中的孤獨感。\n城市記憶在詩中重現。"],
        "Notes.pdf": ["The term \u03bb\u03cc\u03b3\u03bf\u03c2 and the word \u05d1\u05b0\u05bc\u05e8\u05b5\u05d0\u05e9\u05b4\u05c1\u05d9\u05ea appear here."],
        "Plain.pdf": ["An ordinary English page about fictional harbours."],
    })
    lab.choose_and_scan()

    def pages(query):
        return [(match["filename"], match["pdf_page"]) for match in lab.search(query)["matches"]]

    assert pages("孤獨感") == [("詩歌研究.pdf", 1)]
    assert pages("孤") == [("詩歌研究.pdf", 1)], "a single character matches"
    assert pages("研究") == [("詩歌研究.pdf", 1)], "Chinese filenames are searchable"
    assert pages("都市記憶") == [], "characters present but not adjacent do not match"
    assert pages("城市記憶") == [("詩歌研究.pdf", 1)]
    excerpt = lab.search("孤獨感")["matches"][0]["excerpt"]
    assert "孤獨感" in excerpt, excerpt
    for query in ["\u03bb\u03bf\u03b3\u03bf\u03c2", "\u05d1\u05e8\u05d0\u05e9\u05d9\u05ea", "\u03bb\u03cc\u03b3\u03bf\u03c2"]:
        matches = lab.search(query)["matches"]
        assert [match["filename"] for match in matches] == ["Notes.pdf"], query
    greek = lab.search("\u03bb\u03bf\u03b3\u03bf\u03c2")["matches"][0]["excerpt"]
    assert "\u03bb\u03cc\u03b3\u03bf\u03c2" in greek, greek
    with read_index(lab) as db:
        folded = dict(db.execute(
            "select d.path, t.folded_body != '' from documents d join document_pages p on p.source_id=d.source_id "
            "join text_search t on t.rowid=p.text_id").fetchall())
    assert folded == {"詩歌研究.pdf": 1, "Notes.pdf": 1, "Plain.pdf": 0}, folded
    print("PASS: Chinese by character and phrase, unaccented Greek and unpointed Hebrew; English pages store no folded copy")


def word_forms_and_running_heads(lab):
    write_pdf(lab.library / "Atlas.pdf", ATLAS)
    write_pdf(lab.library / "Levee.pdf", ["The condition of the old levee was poor."])
    write_pdf(lab.library / "Floods.pdf", ["Flood conditions changed after the storm."])
    lab.choose_and_scan()

    def check():
        silent = lab.search("silent")["matches"]
        assert silent[0]["pdf_page"] == 3, silent
        assert "Atlas" not in silent[0]["excerpt"] and "valley" in silent[0]["excerpt"], silent[0]
        assert len(silent) == 6, "pages matching only in the running head still follow"
        assert [m["filename"] for m in lab.search("condition")["matches"]] == ["Levee.pdf", "Floods.pdf"]
        assert [m["filename"] for m in lab.search("conditions")["matches"]] == ["Floods.pdf", "Levee.pdf"]
        assert not lab.search('"flood condition"')["matches"], "a quoted phrase stays exact"

    check()
    with sqlite3.connect(lab.profile / "library.sqlite") as db:
        db.execute("drop table stem_search")
        db.execute("alter table documents drop column running_heads")
        db.execute("alter table documents drop column copying_restricted")
        mark_as_version(db, 8)
    lab.driver("open")
    assert query_count(lab, "pragma user_version") == 15
    check()
    (lab.library / "Floods.pdf").unlink()
    lab.driver("scan")
    assert query_count(lab, "select count(*) from stem_search where stem_search match 'condition'") == 1, \
        "a removed file leaves no word stems behind"
    print("PASS: other English word forms match after exact ones, running heads rank last and leave excerpts, "
          "and an index from version 8 is upgraded in place")


def main():
    with tempfile.TemporaryDirectory(dir=ROOT / ".build", prefix="quality 測試 ") as workspace:
        home = Path(workspace)
        for name, test in [("duplicates", duplicate_texts), ("scale", many_copies), ("upgrade", pilot_upgrade),
                           ("scripture upgrade", scripture_index_upgrade),
                           ("quotes", quote_matching),
                           ("scripture", scripture_references),
                           ("question references", references_in_questions),
                           ("identifiers", identifiers),
                           ("filters", filters_and_phrases),
                           ("folding", folded_scripts),
                           ("word forms", word_forms_and_running_heads)]:
            test(Lab(home / name))


if __name__ == "__main__":
    main()
