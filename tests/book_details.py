"""P03 author, publisher and years as a file states them, on invented copyright pages, books and scans."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import json
import sqlite3
import subprocess
import tempfile

from formats import write_epub
from hardening import DRIVER, ROOT, Lab, mark_as_version

HANDBOOK = """FICTIONAL ACADEMIC
Invented House Publishing Plc
50 Imaginary Square, London, WC1B 3DP, UK
First published in Great Britain 1961
This edition published 2004
Copyright \u00a9 Jane Fictor and contributors, 1961, 2004
Jane Fictor has asserted her right under the Copyright, Designs and
Patents Act, 1988, to be identified as Editor of this work.
Cover image \u00a9 A. Painter 2019
All rights reserved. ISBN: HB: 978-0-306-40615-7"""
MONOGRAPH = """Copyright \u00a9 Omar Ficticio, 2019
All rights reserved.
Scripture quotations are from an Invented Version of the Bible,
copyright \u00a9 2021 Council of Nowhere.
Library of Congress Cataloging-in-Publication Data
Names: Ficticio, Omar, 1950- author.
Title: Reeds and rivers : an invented study / Omar Ficticio.
Description: 1 [edition]. | New York : Reed & Quill, 2019. | Includes index."""
ELECTRONIC = """First published 1998
by Marshgate
11 Nowhere Lane, London EC4P 4EE
This edition published in the Marshgate e-Library, 2005.
\u00a9 1998 Lena Fictor
The right of Lena Fictor to be identified as the Author of
this Work has been asserted. All rights reserved."""
ARTICLE = """Tidal memory in an invented estuary
\u00a9 2015 The Authors. Published by Estuary Ltd. This is an open access article."""

EXPECTED = {
    "Handbook.pdf": ("Jane Fictor", "Invented House Publishing", "2004", "1961"),
    "Monograph.pdf": ("Omar Ficticio", "Reed & Quill", "2019", None),
    "Electronic.pdf": ("Lena Fictor", "Marshgate", "1998", None),
    "Article.pdf": (None, "Estuary", "2015", None),
    "Slides.pdf": (None, None, None, None),
    "Two authors.epub": ("Ines Varga; Omar Fabricado", "Lagoon Press", "2011", None),
}


def opening(name):
    """Files that share a page text count as one book, so each opens differently."""
    return f"An invented cormorant opens the {name}."


def write_pdfs(lab, documents):
    subprocess.run([DRIVER, "write", lab.library], input=json.dumps(documents), text=True, env=lab.env, check=True)


def details(lab, match):
    citation = lab.invoke("read_passage", source_id=match["source_id"], page=match.get("pdf_page") or match["section"])
    return tuple(citation.get("unverified_" + name) for name in ["author", "publisher", "year", "first_published"])


def found_details(lab, query="cormorant"):
    found = lab.search(query)
    return {match["filename"]: details(lab, match) for match in found["matches"]}


def stated_details(lab):
    write_pdfs(lab, {
        "Handbook.pdf": {"pages": [opening("handbook"), HANDBOOK], "author": "Jane Fictor;"},
        "Monograph.pdf": {"pages": [opening("monograph"), MONOGRAPH], "author": "USER"},
        "Electronic.pdf": {"pages": [opening("electronic"), ELECTRONIC]},
        "Article.pdf": {"pages": [opening("article"), ARTICLE]},
        "Slides.pdf": {"pages": [opening("slides"), "Copyright law changed in 1998, and presses followed."],
                       "title": "Microsoft Word - Slides draft.doc"},
    })
    write_epub(lab.library / "Two authors.epub", [("One", [opening("novel")])],
               author="Ines Varga</dc:creator><dc:creator>Omar Fabricado",
               more_metadata='<dc:publisher>Lagoon Press</dc:publisher><dc:date>2011-05-02</dc:date>'
                             '<dc:date opf:event="modification">2020-01-01</dc:date>')
    lab.choose_and_scan()

    def check(expected):
        assert found_details(lab) == expected, found_details(lab)
        slides = next(match for match in lab.search("cormorant")["matches"] if match["filename"] == "Slides.pdf")
        assert "unverified_title" not in slides, slides
        for author, filename in [("Ficticio", "Monograph.pdf"), ("Fictor", "Electronic.pdf")]:
            by_author = [match["filename"] for match in lab.search("cormorant", author=author)["matches"]]
            assert filename in by_author, (author, by_author)
        assert not lab.search("cormorant", author="user")["matches"]

    check(EXPECTED)
    # Version 13 stored names as the file wrote them and no publisher or years.
    with sqlite3.connect(lab.profile / "library.sqlite") as index:
        index.executescript("""
            update documents set author='Jane Fictor;' where path='Handbook.pdf';
            update documents set author='USER', attribution='monograph user' where path='Monograph.pdf';
            update documents set author='', attribution='electronic' where path='Electronic.pdf';
            update documents set title='Microsoft Word - Slides draft.doc' where path='Slides.pdf';""")
        mark_as_version(index, 13)
    lab.driver("open")
    # An EPUB states these outside its text, so they return when the file is next read.
    check(EXPECTED | {"Two authors.epub": ("Ines Varga; Omar Fabricado", None, None, None)})
    (lab.library / "Copy.pdf").write_bytes((lab.library / "Handbook.pdf").read_bytes())
    (lab.library / "Monograph.pdf").rename(lab.library / "Renamed.pdf")
    lab.driver("scan")
    renamed = lab.search("cormorant", folder="Renamed")["matches"][0]
    assert details(lab, renamed) == EXPECTED["Monograph.pdf"], details(lab, renamed)
    (lab.library / "Handbook.pdf").unlink()
    lab.driver("scan")
    copy = lab.search("cormorant", folder="Copy")["matches"][0]
    assert details(lab, copy) == EXPECTED["Handbook.pdf"], details(lab, copy)
    print("PASS: author, publisher and years come from what files state, also after an upgrade, copy or move")


def scanned_details(lab):
    lines = ["Copyright \u00a9 Mara Inventa 1987", "First published 1987 by Harbour Press", "All rights reserved"]
    subprocess.run([DRIVER, "write-scans", lab.library],
                   input=json.dumps({"Scan.pdf": [{"columns": ["\n".join(lines)]}]}), text=True, env=lab.env, check=True)
    lab.choose_and_scan()
    assert found_details(lab, "reserved") == {"Scan.pdf": (None, "Harbour Press", "1987", None)}, found_details(lab, "reserved")
    print("PASS: a scanned copyright page gives the same details")


def main():
    with tempfile.TemporaryDirectory(dir=ROOT / ".build", prefix="details 測試 ") as workspace:
        tests = {"stated": stated_details, "scanned": scanned_details}
        with ThreadPoolExecutor() as pool:
            started = {name: pool.submit(test, Lab(Path(workspace) / name)) for name, test in tests.items()}
        failures = {name: finished.exception() for name, finished in started.items() if finished.exception()}
        for name, failure in failures.items():
            print(f"FAIL {name}: {type(failure).__name__} {str(failure)[:900]}")
        assert not failures, list(failures)


if __name__ == "__main__":
    main()
