"""P03 retrieval benchmark: fictional works across disciplines, known answers and no-answer queries."""
from pathlib import Path
import json
import subprocess
import tempfile
import time

from hardening import DRIVER, Lab
from ranking import BOOK_INDEX, FILLER, FIRST_REFERENCES, FOOTNOTE_PAGE, LATER_REFERENCES, PROSE

LIBRARY = {
    "History/Grain markets of a fictional port.pdf": ("Marta Ellison", [
        "Introduction\nThis fictional study follows the harbour ledgers of an imagined port.\nMerchants recorded every cargo by weight and origin.",
        "Prices and scarcity\nGrain prices doubled during the famine winter of the ledgers.\nCity officials bought reserves to calm the markets.",
        "Guilds\nThe bakers guild negotiated bread weights with the council.\nGuild masters kept their own accounts of flour.",
    ]),
    "Education/Formative assessment in rural classrooms.pdf": ("Kwame Asante-Fictus", [
        "Formative assessment gives pupils feedback while learning continues.\nThis fictional report observes twelve village schools.",
        "Exit tickets and peer marking were the most common practices.\nTeachers adjusted lessons after reading the tickets.",
        "Teacher training in rural districts relied on short workshops.\nMentors visited each school twice a term.",
    ]),
    "Computing/Consensus protocols revisited.pdf": ("Lena Fictor", [
        "Distributed systems need agreement among replicas.\nThis fictional survey compares protocol families.",
        "Leader election uses randomized timeouts.\nA candidate becomes leader after votes from a quorum of replicas.",
        "Byzantine faults allow replicas to send conflicting messages.\nTolerating them needs more replicas than crash faults.",
    ]),
    "Literature/Silence and the novel (edited volume).pdf": ("Paul Ortner (ed.)", [
        "Editor's introduction\nThe essays in this fictional volume read narrative silence.",
        "Chapter 2 by Paul Ortner\nWithheld speech structures the narrative of the imagined novel.",
        "Chapter 3 by Ines Varga\nSilence in letters becomes a form of resistance for the narrator.",
    ]),
    "Literature/現代詩歌研究.pdf": ("林虛構", [
        "第一章\n本章討論都市詩歌中的孤獨感。\n詩人以街道描寫內心。",
        "第二章\n記憶與城市空間互相交織。\n舊城的都市記憶在詩中重現。",
    ]),
    "Theology/Prophetic comfort (fictional).pdf": ("Ruth Imaginaria", [
        "The promise in Isa 40:29-31 is read here as a fictional case study.\nThe comfort motif returns in later prophets.",
        "Gospel writers quote the passage, see Mark 1:3.\nThis fictional reading compares the wording.",
    ]),
    "Theology/先知書導論.pdf": ("陳虛構", [
        "導論\n以賽亞書40:31提到等候的人必如鷹展翅上騰。\n本書為虛構的教學材料。",
    ]),
    "Health/Vaccine hesitancy survey.pdf": ("Amara Fictional", [
        "This fictional survey asked parents about vaccine hesitancy.\nRural respondents reported longer travel to clinics.",
        "The confidence interval for trust in nurses was narrow.\nUrban and rural estimates overlapped.",
    ]),
    "Economics/Microfinance and trust.pdf": ("Omar Fabricado", [
        "Group lending relies on trust among borrowers.\nThis fictional study tracks repayment in village groups.",
        "Repayment rates fell when group members moved away.\nLoan officers responded with weekly meetings.",
    ]),
    "Psychology/Working memory load.pdf": ("Jürgen Müller-Fiktiv", [
        "Working memory load was varied with digit spans.\nParticipants recalled sequences under time pressure.",
        "A naïve reading of the results ignores practice effects.\nMüller's fictional replication added a control task.",
    ]),
    "Classics/Virtue terms in a fictional dialogue.pdf": ("Sophia Plasmatike", [
        "The speaker links ἀρετή to practice rather than birth.\nThe term λόγος names both speech and account.",
    ]),
    "Hebrew/Opening words (fictional notes).pdf": ("Avi Bidyoni", [
        "The opening word בְּרֵאשִׁית is discussed in these fictional notes.\nVowel points vary between editions.",
    ]),
    "Copies/Consensus protocols revisited copy.pdf": None,
    "Sociology/Offices of the coast.pdf": ("Rolf Osterly-Fictus", [PROSE, FOOTNOTE_PAGE]),
    "Sociology/Reading Brandvik.pdf": ("Alice Dunmere-Fictus", [
        "Brandvik on bureaucracy is read here beside her critics.\n" + FILLER,
        FIRST_REFERENCES, LATER_REFERENCES, BOOK_INDEX]),
}

# Pages that must come first: lists repeat the searched names more often than the pages that discuss them.
FIRST_ANSWERS = [
    ("discussion before lists", "Brandvik bureaucracy", {"folder": "Reading Brandvik"}, "Reading Brandvik.pdf", 1),
    ("footnotes are not a list", "Brandvik bureaucracy", {}, "Offices of the coast.pdf", 2),
    ("list is the answer", "Dunmere 1992 margins Quill", {"folder": "Reading Brandvik"}, "Reading Brandvik.pdf", 3),
    ("index is the answer", "Quaymaster", {}, "Reading Brandvik.pdf", 4),
    ("common word", "leader election and quorum", {}, "Consensus protocols revisited.pdf", 2),
]

KNOWN_ANSWERS = [
    ("history", "grain prices famine", {}, "Grain markets of a fictional port.pdf", 2),
    ("history", "bakers guild", {}, "Grain markets of a fictional port.pdf", 3),
    ("education", '"formative assessment" feedback', {}, "Formative assessment in rural classrooms.pdf", 1),
    ("education", "teacher training rural", {}, "Formative assessment in rural classrooms.pdf", 3),
    ("computing", "leader election quorum", {}, "Consensus protocols revisited.pdf", 2),
    ("computing", "byzantine faults", {}, "Consensus protocols revisited.pdf", 3),
    ("chapter author", "Varga silence", {}, "Silence and the novel (edited volume).pdf", 3),
    ("author filter", "narrative", {"author": "Ortner"}, "Silence and the novel (edited volume).pdf", 2),
    ("Chinese", "孤獨感", {}, "現代詩歌研究.pdf", 1),
    ("Chinese", "都市記憶", {}, "現代詩歌研究.pdf", 2),
    ("verse variant", "Isaiah 40:29", {}, "Prophetic comfort (fictional).pdf", 1),
    ("verse variant", "以賽亞書40:31", {}, "先知書導論.pdf", 1),
    ("verse variant", "Isa. 40:30", {}, "Prophetic comfort (fictional).pdf", 1),
    ("health", "vaccine hesitancy rural", {}, "Vaccine hesitancy survey.pdf", 1),
    ("health", '"confidence interval"', {}, "Vaccine hesitancy survey.pdf", 2),
    ("economics", "repayment trust", {}, "Microfinance and trust.pdf", 1),
    ("diacritics", "naive Muller", {}, "Working memory load.pdf", 2),
    ("Greek", "λογος", {}, "Virtue terms in a fictional dialogue.pdf", 1),
    ("Hebrew", "בראשית", {}, "Opening words (fictional notes).pdf", 1),
    ("psychology", "working memory load", {}, "Working memory load.pdf", 1),
]

# The query's own words are not in the library; only an alternative wording finds the page.
WORDING_ANSWERS = [
    ("food shortage", ["famine winter", "dearth"], "Grain markets of a fictional port.pdf", 2),
    ("reluctance immunisation", ["vaccine hesitancy", "vaccine refusal"], "Vaccine hesitancy survey.pdf", 1),
    ("urban loneliness", ["孤獨感"], "現代詩歌研究.pdf", 1),
]

NO_ANSWERS = [
    ("absent topic", "quantum chromodynamics", {}),
    ("absent topic", "medieval falconry", {}),
    ("absent Chinese", "黑洞輻射", {}),
    ("absent verse", "Jeremiah 31:31", {}),
    ("absent author", "silence", {"author": "Nobody Imagined"}),
]


def build_library(lab):
    documents = {path: {"pages": pages, "author": author}
                 for path, entry in LIBRARY.items() if entry for author, pages in [entry]}
    subprocess.run([DRIVER, "write", lab.library], input=json.dumps(documents), text=True,
                   env=lab.env, check=True)
    original = lab.library / "Computing/Consensus protocols revisited.pdf"
    copy = lab.library / "Copies/Consensus protocols revisited copy.pdf"
    copy.parent.mkdir(parents=True, exist_ok=True)
    copy.write_bytes(original.read_bytes())
    lab.choose_and_scan()
    lab.driver("bible-on")


def excerpt_is_from_page(lab, match):
    page = lab.invoke("read_passage", source_id=match["source_id"], page=match["pdf_page"])
    flattened = " ".join(page["text"].split())
    fragments = [" ".join(part.split()) for part in match["excerpt"].split("…")]
    return all(fragment in flattened for fragment in fragments if fragment)


def run(lab):
    build_library(lab)
    rows = []
    checked_excerpts = 0
    provenance_failures = []
    for category, query, filters, filename, page in KNOWN_ANSWERS:
        started = time.perf_counter()
        matches = lab.search(query, **filters)["matches"]
        elapsed = (time.perf_counter() - started) * 1000
        ranked = [(match["filename"], match["pdf_page"]) for match in matches[:5]]
        rank = ranked.index((filename, page)) + 1 if (filename, page) in ranked else None
        rows.append((category, query, filters, rank, elapsed))
        for match in matches:
            checked_excerpts += 1
            if "printed_page" in match or not excerpt_is_from_page(lab, match):
                provenance_failures.append((query, match["filename"], match["pdf_page"]))
    for query, other_wordings, filename, page in WORDING_ANSWERS:
        assert not lab.search(query)["matches"], f"{query} alone should find nothing"
        matches = lab.search(query, other_wordings=other_wordings)["matches"][:5]
        assert (filename, page) in [(match["filename"], match["pdf_page"]) for match in matches], (query, matches)
    misplaced = []
    for category, query, filters, filename, page in FIRST_ANSWERS:
        matches = lab.search(query, **filters)["matches"]
        ranked = [(match["filename"], match["pdf_page"]) for match in matches if "missing_word" not in match]
        if ranked[:1] != [(filename, page)]:
            misplaced.append((category, ranked))
    assert not misplaced, f"expected page not first: {misplaced}"
    no_answer_rows = []
    for category, query, filters in NO_ANSWERS:
        matches = lab.search(query, **filters)["matches"]
        no_answer_rows.append((category, query, filters, len(matches)))
    return rows, no_answer_rows, checked_excerpts, provenance_failures


def describe(query, filters):
    return f"`{query}`" + "".join(f" with {key} `{value}`" for key, value in filters.items())


def report(rows, no_answer_rows, checked_excerpts, provenance_failures):
    found = sum(1 for row in rows if row[3])
    first = sum(1 for row in rows if row[3] == 1)
    lines = [
        f"- Known answers in the top five: **{found}/{len(rows)}** (first place {first}/{len(rows)}). Target: at least 18.",
        f"- No-answer queries returning nothing: **{sum(1 for row in no_answer_rows if row[3] == 0)}/{len(no_answer_rows)}**.",
        f"- Excerpts traced back to the same source and PDF page: **{checked_excerpts - len(provenance_failures)}/{checked_excerpts}**; no printed page numbers returned.",
        f"- Helper round trip per search, including process start: median {sorted(row[4] for row in rows)[len(rows) // 2]:.0f} ms.",
        "",
        "| Slice | Query | Rank of expected page |",
        "|---|---|---|",
    ]
    lines += [f"| {category} | {describe(query, filters)} | {rank or 'missing'} |"
              for category, query, filters, rank, _ in rows]
    lines += ["", "| No-answer slice | Query | Matches |", "|---|---|---|"]
    lines += [f"| {category} | {describe(query, filters)} | {count} |"
              for category, query, filters, count in no_answer_rows]
    if provenance_failures:
        lines += ["", "Provenance failures: " + ", ".join(map(str, provenance_failures))]
    return "\n".join(lines), found, no_answer_rows, provenance_failures


def main():
    with tempfile.TemporaryDirectory(prefix="benchmark 測試 ") as workspace:
        results = run(Lab(Path(workspace) / "lab"))
    text, found, no_answer_rows, provenance_failures = report(*results)
    print(text)
    assert found >= 18, f"only {found} of 20 known answers in the top five"
    assert all(row[3] == 0 for row in no_answer_rows), "a no-answer query returned matches"
    assert not provenance_failures, provenance_failures
    print(f"PASS: benchmark {found}/20 known answers in top five, "
          f"{len(FIRST_ANSWERS)}/{len(FIRST_ANSWERS)} list and common-word cases first, "
          f"{len(WORDING_ANSWERS)}/{len(WORDING_ANSWERS)} found by another wording, 5/5 no-answer queries empty, excerpts traced")


if __name__ == "__main__":
    main()
