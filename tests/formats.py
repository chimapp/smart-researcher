"""EPUB, Word, RTF, OpenDocument and text files with synthetic content, plus unreadable and hostile books."""
from pathlib import Path
import hashlib
import subprocess
import sys
import tempfile
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from hardening import ROOT, Lab, read_index  # noqa: E402

CONTAINER = """<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"""


def write_epub(path, chapters, title="Wetland Studies", author="A. Fictional", encryption=None, more_metadata=""):
    """chapters is a list of (heading, paragraphs). encryption is the Algorithm of an encrypted resource."""
    manifest = "".join(
        f'<item id="c{number}" href="text/c{number}.xhtml" media-type="application/xhtml+xml"/>'
        for number in range(len(chapters)))
    spine = "".join(f'<itemref idref="c{number}"/>' for number in range(len(chapters)))
    package = (f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0">'
               f'<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title>'
               f'<dc:creator>{author}</dc:creator>{more_metadata}</metadata><manifest>{manifest}</manifest>'
               f'<spine>{spine}</spine></package>')
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        archive.writestr("META-INF/container.xml", CONTAINER)
        archive.writestr("OEBPS/content.opf", package, compress_type=zipfile.ZIP_DEFLATED)
        if encryption:
            archive.writestr(
                "META-INF/encryption.xml",
                f'<encryption xmlns:enc="http://www.w3.org/2001/04/xmlenc#"><enc:EncryptedData>'
                f'<enc:EncryptionMethod Algorithm="{encryption}"/></enc:EncryptedData></encryption>')
        for number, (heading, paragraphs) in enumerate(chapters):
            body = "".join(f"<p>{paragraph}</p>" for paragraph in paragraphs)
            archive.writestr(
                f"OEBPS/text/c{number}.xhtml",
                f"<html><head><title>ignored</title><style>p{{}}</style></head><body><h1>{heading}</h1>"
                f"{body}<script>ignored()</script></body></html>",
                compress_type=zipfile.ZIP_DEFLATED)


def convert(text, target: Path):
    """Word, RTF and OpenDocument files come from the system converter, as a researcher's files would."""
    source = target.with_suffix(".source.txt")
    source.write_text(text)
    subprocess.run(["textutil", "-convert", target.suffix[1:], str(source), "-output", str(target)],
                   check=True, capture_output=True)
    source.unlink()


def warnings_by_name(lab):
    with read_index(lab) as db:
        return {Path(path).name: warning for path, warning in db.execute("select path, warning from documents")}


def main():
    with tempfile.TemporaryDirectory(dir=ROOT / ".build", prefix="formats ") as workspace:
        lab = Lab(Path(workspace))
        books = lab.library / "Books"
        books.mkdir(parents=True)
        long_chapter = [f"Paragraph {number} about reed beds and marshland turbidity." for number in range(160)]
        write_epub(books / "Wetlands.epub", [
            ("Chapter One: Rivers", ["Deltas flood each spring &amp; recede by summer."]),
            ("Chapter Two: Wetlands", long_chapter + ["Herons nest where the sedge grows tallest."]),
        ])
        write_epub(books / "Fonts only.epub", [("Preface", ["Obfuscated fonts leave the lichen text readable."])],
                   encryption="http://www.idpf.org/2008/embedding")
        write_epub(books / "Protected.epub", [("One", ["Protected dunes text."])],
                   encryption="http://www.w3.org/2001/04/xmlenc#aes128-cbc")
        with zipfile.ZipFile(books / "Inflated.epub", "w", zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("META-INF/container.xml", CONTAINER)
            archive.writestr("OEBPS/content.opf", '<package><manifest><item id="a" href="a.xhtml"/></manifest>'
                                                  '<spine><itemref idref="a"/></spine></package>')
            archive.writestr("OEBPS/a.xhtml", b"\0" * (100 << 20))
        (books / "Damaged.epub").write_bytes(b"PK\x03\x04 not really a book")
        convert("Glacier Notes\n\nMoraines record the retreat of ice.", books / "Glaciers.docx")
        convert("Tundra permafrost thaws unevenly.", books / "Tundra.rtf")
        convert("Savanna grasses recover after fire.", books / "Savanna.odt")
        convert("Mangrove roots trap sediment.", books / "Mangroves.doc")
        (books / "Steppe.txt").write_text("Steppe winds shape the loess.\n")
        (books / "Kindle book.mobi").write_bytes(b"BOOKMOBI")
        (books / "Shared draft.gdoc").write_text('{"url": "https://docs.google.com/document/d/x"}')
        (books / "Layout.pages").write_bytes(b"PK")
        originals = {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in books.iterdir()}

        lab.driver("select")
        lab.driver("scan", timeout=120)
        coverage = lab.search("moraines")["coverage"]
        assert coverage["total_files"] == 13 and coverage["searchable_files"] == 7, coverage
        assert coverage["unreadable_formats"] == 3, coverage

        warnings = warnings_by_name(lab)
        assert warnings["Kindle book.mobi"] == "Kindle format"
        assert warnings["Shared draft.gdoc"] == "Google Docs link"
        assert warnings["Layout.pages"] == "Pages document"
        assert warnings["Protected.epub"] == "Locked or copying restricted", warnings
        assert warnings["Inflated.epub"] == "No text found", warnings
        assert warnings["Damaged.epub"] == "Unreadable EPUB", warnings
        assert warnings["Fonts only.epub"] == "", warnings

        for term, filename, expected_format in [
            ("moraines", "Glaciers.docx", "docx"), ("permafrost", "Tundra.rtf", "rtf"),
            ("savanna", "Savanna.odt", "odt"), ("mangrove", "Mangroves.doc", "doc"),
            ("loess", "Steppe.txt", "txt"), ("lichen", "Fonts only.epub", "epub"),
        ]:
            match = lab.search(term)["matches"][0]
            assert match["filename"] == filename, match
            assert lab.invoke("read_passage", source_id=match["source_id"], page=match["section"])["format"] == expected_format
            assert "pdf_page" not in match and match["section"] == 1, match

        herons = lab.search("herons")["matches"][0]
        assert herons["chapter"] == "Chapter Two: Wetlands" and herons["section"] > 2, herons
        assert herons["unverified_title"] == "Wetland Studies" and herons["unverified_author"] == "A. Fictional"
        assert not lab.search("ignored")["matches"], "EPUB head and script text must not be indexed"
        passage = lab.invoke("read_passage", source_id=herons["source_id"], page=herons["section"], context=1)
        assert "Herons nest" in passage["text"] and passage["chapter"] == "Chapter Two: Wetlands"
        assert {item["position"] for item in passage["adjoining_pages"]} == {"before"}
        assert all("section" in item and "pdf_page" not in item for item in passage["adjoining_pages"])
        deltas = lab.search("deltas")["matches"][0]
        assert deltas["chapter"] == "Chapter One: Rivers" and deltas["section"] == 1
        assert "Deltas flood each spring & recede" in lab.invoke(
            "read_passage", source_id=deltas["source_id"], page=1)["text"]

        check = lab.check_quote(source_id=herons["source_id"], text="Herons nest where the sedge")
        assert check["match"] == "exact" and check["sections"] == [herons["section"]], check
        assert "pdf_pages" not in check and "verbatim_text" in check["occurrences"][0], check
        assert not lab.search("dunes")["matches"], "copy-protected text must not be indexed"

        lab.driver("scan", timeout=60)
        assert {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in books.iterdir()} == originals
    print("PASS: EPUB chapters, Word, RTF, OpenDocument and text by section; Kindle, Google Docs, Pages, "
          "protected and oversized books listed with reasons; originals unchanged")


if __name__ == "__main__":
    main()
