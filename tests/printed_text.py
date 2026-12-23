"""P03 search and quotes on text as books print it: split words, joined letters, wrapped Chinese and page breaks."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import sqlite3
import tempfile
import unicodedata

from hardening import ROOT, Lab, mark_as_version, read_index, write_pdf
from search_quality import write_unicode_pdfs

FILLER = "\n".join(["Unrelated opening sentence of this invented page."] * 14) + "\n"


def filenames(lab, query, **arguments):
    return [match["filename"] for match in lab.search(query, **arguments)["matches"] if "missing_word" not in match]


def split_and_joined_words(lab):
    write_unicode_pdfs(lab, {
        "Hyphen.pdf": [FILLER + "The invented town used inter-\ndisciplinary methods and its well-\nbeing grew."],
        "Compound.pdf": ["A fictional Anglo-\nSaxon ledger."],
        "Thinkers.pdf": ["Weber argued that bureaucracy grows. Dewey on experience and schooling."],
    })
    (lab.library / "Letters.txt").write_text("The invented o\ufb03ce kept an e\ufb00ective list of co\u00adoperative farms.")
    lab.choose_and_scan()

    def check():
        for query in ["interdisciplinary", "interdisciplinary methods", '"used interdisciplinary methods and"',
                      "wellbeing", "well-being"]:
            assert filenames(lab, query) == ["Hyphen.pdf"], query
        excerpt = lab.search("interdisciplinary")["matches"][0]["excerpt"]
        assert "disciplinary methods" in excerpt, excerpt
        assert not filenames(lab, "AngloSaxon") and filenames(lab, "Anglo-Saxon") == ["Compound.pdf"]
        for query in ["office", '"invented office kept"', "effective", "cooperative farms"]:
            assert filenames(lab, query) == ["Letters.txt"], query

    check()
    for query in ["Dewey's", "Dewey\u2019s experience", "Weber's bureaucracy", "l'experience"]:
        assert filenames(lab, query) == ["Thinkers.pdf"], query
    # Version 12 had no column for words written whole.
    with sqlite3.connect(lab.profile / "library.sqlite") as index:
        index.executescript("""
            create virtual table older using fts5(body, title_keywords, folded_body, folded_title,
                tokenize='unicode61 remove_diacritics 2');
            insert into older(rowid,body,title_keywords,folded_body,folded_title)
                select rowid,body,title_keywords,folded_body,folded_title from text_search;
            drop table text_search;
            alter table older rename to text_search;
            drop table stem_search;
            create virtual table stem_search using fts5(body, title_keywords, content='',
                tokenize='porter unicode61 remove_diacritics 2');
            insert into stem_search(rowid,body,title_keywords) select rowid,body,title_keywords from text_search;""")
        mark_as_version(index, 12)
    lab.driver("open")
    check()
    (lab.library / "Hyphen.pdf").unlink()
    lab.driver("scan")
    assert not filenames(lab, "interdisciplinary")
    with read_index(lab) as index:
        assert not index.execute("select 1 from stem_search where stem_search match 'interdisciplinary'").fetchall(), \
            "a removed file leaves no words behind"
    print("PASS: words split at line ends, joined letters and possessives are found, also after an upgrade")


def wrapped_chinese(lab):
    write_unicode_pdfs(lab, {"都市.pdf": ["虛構前言一段文字，與主題無關。\n" * 30 + "本章說明都市\n記憶如何形成。"]})
    lab.choose_and_scan()
    match = lab.search("都市記憶")["matches"][0]
    assert "記憶如何" in match["excerpt"], match["excerpt"]
    quote = lab.check_quote(match["source_id"], "本章說明都市記憶如何形成")
    assert quote["match"] == "normalized" and quote["occurrences"][0]["pdf_text"] == "本章說明都市\n記憶如何形成", quote
    assert lab.check_quote(match["source_id"], "本章說明城市記憶如何形成")["match"] == "none"
    print("PASS: Chinese that wraps onto a new line shows in excerpts and passes the quote check")


def page_breaks(lab):
    topics = ["Grain", "Harbours", "Mills", "Reeds", "Silt", "Bridges"]
    pages = [f"A Fictional Civic History\n{topic} open this page of the volume.\n{topic} also close it.\n{number}"
             for number, topic in enumerate(topics, 1)]
    pages[2] = "A Fictional Civic History\nMills turned slowly.\nThe claim is that memory is always\n3"
    pages[3] = "A Fictional Civic History\na civic prac-\n4"
    pages[4] = "A Fictional Civic History\ntice shaped by ritual and song.\n5"
    write_pdf(lab.library / "Civic.pdf", pages)
    write_pdf(lab.library / "Other.pdf", ["Memory is civic.", "Always a practice, never a claim."])
    write_unicode_pdfs(lab, {"分頁.pdf": ["虛構的第一頁說明都市記憶", "如何形成以及如何消失。"]})
    lab.choose_and_scan()
    source_id = lab.search("ritual")["matches"][0]["source_id"]

    quote = lab.check_quote(source_id, "The claim is that memory is always a civic")
    assert quote["match"] == "normalized" and quote["pdf_pages"] == [3] and not quote["multiple"], quote
    assert quote["occurrences"][0]["continues_on_next_page"] is True, quote
    assert "Fictional Civic History" not in quote["occurrences"][0]["pdf_text"], quote
    split_word = lab.check_quote(source_id, "a civic practice shaped by ritual")
    assert split_word["pdf_pages"] == [4] and split_word["match"] == "normalized", split_word
    on_one_page = lab.check_quote(source_id, "memory is always")
    assert on_one_page["match"] == "exact" and "continues_on_next_page" not in on_one_page["occurrences"][0]
    assert lab.check_quote(source_id, "memory is always a private")["match"] == "none"

    for arguments in [{}, {"source_id": source_id}, {"folder": "Civic"}]:
        found = lab.search('"claim is that memory is always a civic"', **arguments)
        match = found["matches"][0]
        assert (match["filename"], match["pdf_page"]) == ("Civic.pdf", 3) and match["continues_on_next_page"], found
        assert found["matching_books"] == 1 and "always a civic" in match["excerpt"], found
    assert not lab.search('"claim is that memory is always a civic"', folder="Other")["matches"]
    assert not lab.search('"claim is that memory is always a civic" absentword')["matches"]
    chinese = lab.search('"都市記憶如何形成"')["matches"]
    assert [(match["filename"], match["pdf_page"]) for match in chinese] == [("分頁.pdf", 1)], chinese
    print("PASS: quotes and quoted phrases that run over a page break are found and say so")


def folder_names(lab):
    for folder, name in [(unicodedata.normalize("NFD", "Théologie"), "One.txt"), ("ÉTUDES", "Two.txt"), ("Plain", "Three.txt")]:
        (lab.library / folder).mkdir(parents=True)
        (lab.library / folder / name).write_text(f"A fictional covenant in {name}.")
    lab.choose_and_scan()
    for folder, name in [("Théologie", "One.txt"), ("théologie", "One.txt"), ("études", "Two.txt"), ("plain", "Three.txt")]:
        assert filenames(lab, "covenant", folder=folder) == [name], folder
    assert not filenames(lab, "covenant", folder="Absent")
    print("PASS: the folder filter ignores case, accents and how the Mac stores them")


def main():
    with tempfile.TemporaryDirectory(dir=ROOT / ".build", prefix="printed 測試 ") as workspace:
        tests = {"words": split_and_joined_words, "chinese": wrapped_chinese, "breaks": page_breaks, "folders": folder_names}
        with ThreadPoolExecutor() as pool:
            started = {name: pool.submit(test, Lab(Path(workspace) / name)) for name, test in tests.items()}
        failures = {name: finished.exception() for name, finished in started.items() if finished.exception()}
        for name, failure in failures.items():
            print(f"FAIL {name}: {type(failure).__name__} {str(failure)[:300]}")
        assert not failures, list(failures)


if __name__ == "__main__":
    main()
