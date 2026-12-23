"""P03 reading several pages in one call: one size limit for all of them, nothing left out without saying so."""
from pathlib import Path
import json
import tempfile

from hardening import ROOT, Lab, write_pdf

MAX_TEXT_CHARACTERS = 6000
SENTENCE = "The harbour clerk copied page {page} line {line} into the fictional register. "


def dense_page(page, characters):
    lines = []
    while sum(map(len, lines)) + len(lines) < characters:
        lines.append(SENTENCE.format(page=page, line=len(lines)).strip())
    return "\n".join(lines)[:characters].strip()


def text_returned(response):
    parts = [response, *response.get("other_pages", []), *response.get("adjoining_pages", [])]
    return sum(len(part.get("text", "")) for part in parts)


def read_all(lab, wanted, together):
    """Reads pages to their end, one per call or as many as fit. Returns the texts, calls and bytes returned."""
    waiting = [dict(source_id=source_id, page=page, offset=0) for source_id, page in wanted]
    texts, calls, returned_bytes = {}, 0, 0
    while waiting:
        first, others = waiting[0], waiting[1:6] if together else []
        arguments = {key: value for key, value in first.items() if value or key != "offset"}
        if others:
            arguments["other_pages"] = [dict(source_id=item["source_id"], page=item["page"]) for item in others]
        response = lab.invoke("read_passage", **arguments)
        calls += 1
        returned_bytes += len(json.dumps(response, ensure_ascii=False).encode())
        assert text_returned(response) <= MAX_TEXT_CHARACTERS, text_returned(response)
        unfinished = []
        for item in [response, *response.get("other_pages", [])]:
            key = (item["source_id"], item["pdf_page"])
            texts[key] = texts.get(key, "") + item["text"]
            if "next_offset" in item:
                unfinished.append(dict(source_id=key[0], page=key[1], offset=item["next_offset"]))
        not_read = [dict(item, offset=0) for item in response.get("not_read", [])]
        assert len(not_read) + 1 + len(response.get("other_pages", [])) == 1 + len(others), response
        waiting = unfinished + not_read + waiting[1 + len(others):]
    return texts, calls, returned_bytes


def several_pages(lab):
    write_pdf(lab.library / "Dense.pdf", [dense_page(page, 2900) for page in range(1, 7)])
    write_pdf(lab.library / "Short.pdf", [dense_page(page, 700) for page in range(1, 7)])
    lab.choose_and_scan()
    dense, short = (lab.search("harbour", folder=name)["matches"][0]["source_id"] for name in ["Dense", "Short"])
    for name, source_id, most_calls in [("dense", dense, 3), ("short", short, 1)]:
        wanted = [(source_id, page) for page in range(1, 7)]
        alone, calls_alone, bytes_alone = read_all(lab, wanted, together=False)
        together, calls, returned_bytes = read_all(lab, wanted, together=True)
        assert together == alone and len(together) == 6, "the same text either way"
        assert calls <= most_calls and calls_alone == 6, (calls, calls_alone)
        assert returned_bytes <= bytes_alone * 1.02, f"fewer calls cost more text: {returned_bytes} against {bytes_alone}"
        print(f"  six {name} pages: {calls_alone} calls and {bytes_alone} bytes one by one, "
              f"{calls} and {returned_bytes} together")

    mixed = lab.invoke("read_passage", source_id=short, page=2, other_pages=[
        dict(source_id=dense, page=1), dict(source_id="0" * 16, page=1), dict(source_id=short, page=99),
        dict(source_id=short, page=3)])
    first, missing_source, missing_page, last = mixed["other_pages"]
    assert first["filename"] == "Dense.pdf" and first["revision"] and first["text"].startswith("The harbour clerk")
    assert last["pdf_page"] == 3 and "filename" not in last, "a book already described is not described again"
    for missing in [missing_source, missing_page]:
        assert "text" not in missing and "(SR-" in missing["error"], missing
    assert "not_read" not in mixed

    with_context = lab.invoke("read_passage", source_id=dense, page=2, context=1,
                              other_pages=[dict(source_id=dense, page=5), dict(source_id=dense, page=6)])
    assert len(with_context["adjoining_pages"]) == 2 and text_returned(with_context) <= MAX_TEXT_CHARACTERS
    assert [item["page"] for item in with_context["not_read"]] == [5, 6], with_context["not_read"]

    for invalid in ["text", [dict(source_id=short)], [dict(source_id=short, page=0)], [dict(source_id=short, page=True)],
                    [dict(source_id="x", page=1, path="/etc")], [dict(source_id=short, page=1)] * 6]:
        lab.invoke("read_passage", True, source_id=short, page=1, other_pages=invalid)
    print("PASS: several pages in one call share one size limit; pages that do not fit or cannot be read are named")


def main():
    with tempfile.TemporaryDirectory(dir=ROOT / ".build", prefix="reading 測試 ") as workspace:
        several_pages(Lab(Path(workspace) / "lab"))


if __name__ == "__main__":
    main()
