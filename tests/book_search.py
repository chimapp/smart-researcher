"""P03 book-first search: every book listed once, several wordings, partial matches, one book, response size limits."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import json
import sqlite3
import tempfile

from hardening import ROOT, Lab, mark_as_version, write_pdf
from search_quality import write_unicode_pdfs

# Page lines that differ only in a number would count as a running head.
SYLLABLES = ["ba", "con", "di", "ter", "mo", "ra", "li", "ven", "sta"]
MAX_SEARCH_BYTES = 4500
MAX_QUOTE_BYTES = 6000


def response_bytes(response):
    return len(json.dumps(response, ensure_ascii=False, separators=(",", ":")).encode())


def listed_books(lab, query, **arguments):
    """Follows next_cursor to the end; returns the first response and every listed source ID."""
    first = response = lab.search(query, **arguments)
    listed = list(dict.fromkeys(match["source_id"] for match in first["matches"]))
    while True:
        assert response_bytes(response) <= MAX_SEARCH_BYTES, response_bytes(response)
        listed += [book["source_id"] for book in response.get("other_books", [])]
        if "next_cursor" not in response:
            return first, listed
        response = lab.search(query, cursor=response["next_cursor"], **arguments)
        assert not response["matches"] and response["matching_books"] == first["matching_books"], response


def dominant_book(lab):
    write_pdf(lab.library / "Dominant.pdf", [
        f"Ember ember ember ember beside {first}{second}." for first in SYLLABLES for second in SYLLABLES])
    for book in range(52):
        (lab.library / f"Quiet {book:02}.txt").write_text(
            f"One ember in volume {book}. " + "Other fictional words follow here. " * 9)
    lab.choose_and_scan()
    first, listed = listed_books(lab, "ember")
    assert first["matching_books"] == 53 and len(listed) == len(set(listed)) == 53, (first["matching_books"], len(listed))
    assert len({match["source_id"] for match in first["matches"]}) == 6, "one passage from each of six books"
    top = first["matches"][0]
    assert top["filename"] == "Dominant.pdf" and top["matching_pages"] == 81, top
    assert first["other_books"][0]["matching_pages"] == 1 and first["other_books"][0]["section"] == 1, first

    pages, cursor = [], {}
    while True:
        inside = lab.search("ember", source_id=top["source_id"], **cursor)
        assert inside["matching_pages"] == 81 and response_bytes(inside) <= MAX_SEARCH_BYTES
        pages += [match["pdf_page"] for match in inside["matches"]]
        if "next_cursor" not in inside:
            break
        cursor = {"cursor": inside["next_cursor"]}
    assert sorted(pages) == list(range(1, 82)), pages

    (lab.library / "Quiet 07.txt").unlink()
    first, listed = listed_books(lab, "ember")
    assert len(listed) == len(set(listed)) == 52, "a missing file is left out without hiding another book"
    print("PASS: 53 matching books listed once each with totals despite one dominant book; 81 pages paged inside it")


def wordings_and_partial_matches(lab):
    write_pdf(lab.library / "Famine.pdf", ["The famine winter emptied the fictional granaries."])
    write_pdf(lab.library / "Shortage.pdf", ["A food shortage closed the imagined market."])
    write_pdf(lab.library / "Both.pdf", ["Famine, or food shortage, is the invented theme."])
    write_pdf(lab.library / "Ports.pdf", ["Harbour taxation shaped the imagined port."])
    lab.choose_and_scan()

    def names(query, **arguments):
        return [match["filename"] for match in lab.search(query, **arguments)["matches"]]

    assert set(names("famine")) == {"Famine.pdf", "Both.pdf"}
    merged = lab.search("famine", other_wordings=["food shortage"])
    assert merged["matching_books"] == 3 and len(merged["matches"]) == 3, merged
    assert all(match["matching_pages"] == 1 for match in merged["matches"]), "a page found twice counts once"
    same_word = ["Famine", "FAMINE", "fámine", " famine ", "Fámine"]
    assert lab.search("famine", other_wordings=same_word + ["food shortage"])["matching_books"] == 3, \
        "spellings that search alike take no room"
    refusal = lab.invoke("search_library", True, query="famine", other_wordings=["a", "b", "c", "d", "e"])
    assert "at most 4 other_wordings" in refusal, refusal
    lab.invoke("search_library", True, query="famine", other_wordings=[""])
    lab.invoke("search_library", True, query="famine", other_wordings="food")

    partial = lab.search("harbour taxation medieval")
    assert partial["matching_books"] == 0 and partial["partial_match_books"] == 1, partial
    assert partial["matches"][0]["filename"] == "Ports.pdf" and partial["matches"][0]["missing_word"] == "medieval"
    inside = lab.search("harbour taxation medieval", source_id=partial["matches"][0]["source_id"])
    assert inside["matches"][0]["missing_word"] == "medieval", inside
    assert not names("harbour medieval"), "two words both have to match"
    assert not names('"harbour medieval" imagined port'), "a quoted phrase has to match"
    both = lab.search("famine food shortage")
    assert both["matches"][0]["filename"] == "Both.pdf" and "missing_word" not in both["matches"][0], both
    assert both["matching_books"] == 1 and both["partial_match_books"] == 1, both
    print("PASS: other wordings merge into one list; matches missing one word follow, named, and phrases stay required")


def running_head_counts(lab):
    chapters = ["Notes on silt.", "The delta grows each year.", "Clay and reeds.", "Mill wheels turn.",
                "A delta map.", "Closing remarks."]
    write_pdf(lab.library / "Delta Atlas.pdf",
              [f"Atlas of the Delta\nFictional: {text}" for text in chapters] + ["Atlas of the Delta"])
    write_pdf(lab.library / "Reeds.pdf", ["Reeds grow beside the delta."])
    lab.choose_and_scan()
    counts = {match["filename"]: match["matching_pages"] for match in lab.search("delta")["matches"]
              if "matching_pages" in match}
    assert counts == {"Delta Atlas.pdf": 2, "Reeds.pdf": 1}, f"running heads are not mentions: {counts}"
    title_only = lab.search("Atlas")["matches"][0]
    assert title_only["filename"] == "Delta Atlas.pdf" and title_only["matching_pages"] == 0, title_only
    pages = lab.search("Atlas", source_id=title_only["source_id"])["matches"]
    assert all(match["excerpt"].strip() for match in pages), f"a page of repeated lines still shows its text: {pages}"
    print("PASS: a book's page count leaves out pages that match only in a running head or the title")


def word_form_ranking(lab):
    texts = {"A weak.txt": "One of the conditions is named here. " + "Other fictional words follow here. " * 40,
             "B strong.txt": "Conditions, conditions and more conditions.",
             "C other.txt": "Nothing related."}
    lab.library.mkdir(parents=True)
    for name, text in texts.items():
        (lab.library / name).write_text(text)
    lab.choose_and_scan()

    def check():
        matches = lab.search("condition")["matches"]
        assert [match["filename"] for match in matches] == ["B strong.txt", "A weak.txt"], matches
        assert [match["matching_pages"] for match in matches] == [1, 1], matches

    check()
    # Version 11 stored no word positions, so matches of other word forms had no score.
    with sqlite3.connect(lab.profile / "library.sqlite") as index:
        index.executescript("""
            drop table stem_search;
            create virtual table stem_search using fts5(body, title_keywords, content='', detail='column',
                tokenize='porter unicode61 remove_diacritics 2');
            insert into stem_search(rowid,body,title_keywords) select rowid,body,title_keywords from text_search;""")
        mark_as_version(index, 11)
    lab.driver("open")
    check()
    print("PASS: other word forms rank by relevance and count as mentions, also after an upgrade")


def response_limits(lab):
    long_name = "虛構的長篇書名研究資料彙編與註釋" * 4
    chinese_page = "\n".join(["本章討論河流三角洲的沉積作用與古代城市的關係。"] * 40)
    write_unicode_pdfs(lab, {f"{index:02} {long_name}.pdf": [f"第{index}卷。\n" + chinese_page] for index in range(30)},
                       authors={f"{index:02} {long_name}.pdf": "虛構作者" * 30 for index in range(30)})
    lab.choose_and_scan()
    first, listed = listed_books(lab, "三角洲")
    assert first["matching_books"] == 30 and len(set(listed)) == len(listed) == 30, len(listed)
    assert len(first["matches"]) == 6
    for match in first["matches"]:
        assert match["source_id"] and match["pdf_page"] == 1 and "三角洲" in match["excerpt"], match

    source_id = first["matches"][0]["source_id"]
    long_quote = lab.invoke("read_passage", source_id=source_id, page=1)["text"][:900]
    assert len(long_quote) > 300, len(long_quote)
    many = lab.invoke("verify_quote", quotes=[dict(source_id=source_id, text=long_quote)] * 10)
    assert response_bytes(many) <= MAX_QUOTE_BYTES, response_bytes(many)
    checked = len(many["results"])
    assert checked >= 1 and many["not_checked"] == list(range(checked + 1, 11)), many["not_checked"]
    short = lab.invoke("verify_quote", quotes=[dict(source_id=source_id, text="古代城市"),
                                               dict(source_id=source_id, text="不存在的句子"),
                                               dict(source_id="0" * 16, text="古代城市")])
    assert [check["match"] for check in short["results"]] == ["exact", "none", "unavailable"], short
    assert "not_checked" not in short
    for invalid in [[], [dict(source_id=source_id)], [dict(source_id=source_id, text="a", page=1)], "text",
                    [dict(source_id=source_id, text="a")] * 11]:
        lab.invoke("verify_quote", True, quotes=invalid)
    print("PASS: long Chinese titles and passages stay within the limits; nothing is left out without saying so")


def main():
    with tempfile.TemporaryDirectory(dir=ROOT / ".build", prefix="books 測試 ") as workspace:
        tests = {"dominant": dominant_book, "wordings": wordings_and_partial_matches,
                 "heads": running_head_counts, "forms": word_form_ranking, "limits": response_limits}
        with ThreadPoolExecutor() as pool:
            for finished in [pool.submit(test, Lab(Path(workspace) / name)) for name, test in tests.items()]:
                finished.result()


if __name__ == "__main__":
    main()
