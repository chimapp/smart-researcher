"""P03 ranking of reference lists and book indexes, and common words that a search leaves out. All works are fictional."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import json
import sqlite3
import tempfile

from hardening import ROOT, Lab, mark_as_version
from search_quality import write_unicode_pdfs

FILLER = ("The chapter follows the harbour office through three decades of reform.\n"
          "Clerks kept registers, answered petitions and waited for instructions.\n"
          "Their letters show how slowly a new rule reached the smaller towns.\n") * 6

PROSE = "Brandvik describes bureaucracy as a promise of equal treatment.\n" + FILLER

FIRST_REFERENCES = """References
Aldermoor, P. (1979). Bureaucracy and the parish clerk. Tidewater Press.
Brandvik, H. (1981). Bureaucracy before the telegraph. Journal of Imagined
Administration, 12(3), 45-67.
Brandvik, H. (1984). Bureaucracy and its petitioners. In R. Osterly (Ed.), Offices
of the coast (pp. 88-120). Northmarsh University Press.
Brandvik, H., & Osterly, R. (1986). Measuring bureaucracy. Invented Review of
Sociology, 4, 101-119.
Brandvik, H. (1987). Bureaucracy and trust. Tidewater Press.
Calloway-Finch, T. (1990). The ledger state. Harrowgate: Quill and Sons."""

LATER_REFERENCES = """Dunmere, Alice. 1992. Bureaucracy at the Margins. Harrowgate: Quill and Sons.
———. 1995. "Brandvik and Bureaucracy Reconsidered." Invented Review of Sociology 13 (2):
201-24.
Estermont, Viktor. 1998. Brandvik on Bureaucracy: A Reader. Northmarsh: Northmarsh
University Press.
van der Holt, Jan. 2001. Bureaucracy without Brandvik. Tidewater Press.
Ibbotson, Clara, and Paul Reyes. 2004. "Bureaucracy, Brandvik and After." Journal of
Imagined Administration 35 (1): 9-31.
Jarrow, Nils. 2007. The Quaystone Papers. Harrowgate: Quill and Sons."""

NUMBERED_REFERENCES = """[11] H. Brandvik, "Queues in bureaucracy," J. Imagined Syst., vol. 4, no. 2, pp. 11-19, 1991.
[12] R. Osterly and T. Finch, "Bureaucracy as a network," in Proc. Fict. Conf. Offices, 1994,
pp. 201-210.
[13] H. Brandvik, Bureaucracy Machines. Harrowgate: Quill, 1996.
[14] L. Marrow, "Scheduling bureaucracy," J. Imagined Syst., vol. 9, no. 1, pp. 3-17, 1999.
[15] H. Brandvik, "Bureaucracy at scale," J. Imagined Syst., vol. 12, no. 4, pp. 77-90, 2002.
[16] S. Pell, "Brandvik revisited," J. Imagined Syst., vol. 15, no. 3, pp. 40-52, 2005."""

CHINESE_REFERENCES = """參考文獻
林虛構（1998）。《官僚制度與港口》。臺北：虛構出版社。
陳想像（2001）。〈官僚制度的信任〉。《想像社會學報》，12（3），45-67。
王無名（2004）。《官僚制度研究》。香港：杜撰書局。
張假設（2008）。〈再論官僚制度〉。《想像社會學報》，19（1），1-30。
黃虛擬（2011）。《官僚制度史》。臺北：虛構出版社。"""

BOOK_INDEX = """Index
accountability, 14, 88-90
Aldermoor, P., 12, 45
Brandvik, Helga, 3, 17-22, 45, 101; on bureaucracy,
18, 21; on trust, 60-64
bureaucracy, 3, 9, 17-22, 60; critics of, 71, 74
clerks, 30-41, 77
Dunmere, Alice, 71-73
Estermont, Viktor, 72, 80
harbour office, 5-12, 30
Ibbotson, Clara, 74, 81
ledgers, 33, 40, 92
petitions, 41-44, 60
Quaymaster, the, 95
registers, 30, 33, 36
trust, 60-64, 88"""

# Mentions the author and topic as often as a reference list does, but argues in its own words.
FOOTNOTE_PAGE = """Brandvik calls bureaucracy a slow conversation between strangers.1 Her account of
bureaucracy has been read as praise, yet Brandvik lists its failures too.2 Later writers on
bureaucracy borrowed the image and left out the doubts that Brandvik placed beside it.3
The petitions suggest that clerks saw themselves in the same way: patient, tired and proud.4
1 Helga Brandvik, Bureaucracy and Trust (Harrowgate: Tidewater Press, 1987), 45-67.
2 Brandvik, Bureaucracy and Trust, 70. See also Alice Dunmere, Bureaucracy at the Margins
(Harrowgate: Quill and Sons, 1992), 12.
3 Viktor Estermont, Brandvik on Bureaucracy (Northmarsh: Northmarsh University Press, 1998), 9.
4 Ibid., 14; cf. Clara Ibbotson, "Bureaucracy, Brandvik and After," Journal of Imagined
Administration 35 (2004): 9-31."""

# Other pages with names, years or numbers in rows that are not reference lists or indexes.
LOOKALIKES = {
    "Chronology": "Chronology of Brandvik and bureaucracy\n" + "\n".join(
        f"{year} Brandvik writes on bureaucracy from the harbour office." for year in range(1978, 1990)),
    "Contents": "Contents\n" + "\n".join(
        f"Chapter {number} Brandvik and bureaucracy, part {number} {number * 14}" for number in range(1, 13)),
    "Table": "Bureaucracy scores, after Brandvik\n" + "\n".join(
        f"{town} 1,2{index} 4{index} 0.{index}7 bureaucracy" for index, town in enumerate(
            ["Aldport", "Brimsey", "Corrow", "Dunmere", "Eastholt", "Farrow", "Gullhaven", "Harrowgate", "Inchmoor",
             "Jarrow", "Kelpness", "Lowmarsh"])),
    "Literature review": """Studies of bureaucracy began with small towns (Brandvik, 1974; Barrow & Okafor, 1983) and
moved to larger ones later (Brandvik, 1990). Brandvik (1996, pp. 201-219) argued that bureaucracy
Weber, Marx and Brandvik were often cited together, though Ekdahl (2010) doubts the link.
Harbour Press published three accounts of bureaucracy in 1996, 2003 and 2010, and a Review
followed (Lind, 2011; Brandvik, 2012; Osterly, 1986, 1987, 1991). None measured bureaucracy directly.""",
    "Endnotes": """Notes to Chapter 3
1. Brandvik argues this at length, although her evidence comes from one mill: Bureaucracy (1974), 12.
2. The register for 1883 is missing. I rely on the copy Brandvik describes in "Bureaucracy," 15.
3. On the clerks' pay, see Dray, "An Unlikely Bureaucracy," 203; Brandvik takes a different view.
4. The word "bureaucracy" had a wider sense in the 1880s, and Brandvik includes the yard and the quay.
5. Brandvik, Bureaucracy, 88. The letter is undated but mentions the storm of 1887.
6. This was the third petition on bureaucracy that year. Brandvik found the first two unanswered.""",
    "Results": "\n".join(
        f"In group {number}, the mean was {number}.4, 95% answered Brandvik on bureaucracy, and 12 were lost."
        for number in range(1, 13)),
    "Interview": "\n".join(
        f"{speaker}: Brandvik asked what bureaucracy meant in {year}, and nobody answered her directly." for speaker, year in
        zip(["Marrow, L.", "Pell, S."] * 6, range(1980, 1992))),
}

# Further styles, each repeating "mill" more often than a page that only mentions one.
OTHER_LISTS = {
    "MLA": """Works Cited
Abernathy, Joan. The Quiet Mill. Fictional House, 1974.
Barrow, Peter, and Lin Okafor. "A Mill of Paper." Imagined Quarterly, vol. 8, no. 2, 1983,
pp. 14-39.
Castellan, Ruth, editor. Letters from the Mill. Invented UP, 1990.
Dray, Simon. "An Unlikely Mill." Collected Fictions, edited by Mara Lind, Harbour Press,
1996, pp. 201-19.
---. The Second Mill. Harbour Press, 2003.
Ekdahl, Nina. Salt and Ink. Translated by O. Brandt, Fictional House, 2010.""",
    "Vancouver": """12. Smithson J, Doering K, Alvarez P. Imagined mill accidents. J Fict Med. 1998;12(4):233-9.
13. Okonjo A. Mill letters. Lancet Imag. 2001;357:1120-4.
14. Tanaka R, Weiss L. A fictional mill trial. BMJ Invent. 2004;328(7431):88-91.
15. Porter M, Singh D, Yilmaz E, et al. Mill nurses and trust. J Fict Med. 2007;21(1):9-17.
16. Quist H. Counting mill patients. Epidemiol Imag. 2009;20(3):401-7.
17. Rahman S, Cole T. The last mill. Int J Invent. 2012;41(2):512-20.""",
    "German": """Literaturverzeichnis
Ahrens, Karl: Die stille Mill. Berlin: Erfundener Verlag 1961.
Bachmeier, Lotte: Mill und Vertrauen. In: Zeitschrift f\u00fcr erdachte Soziologie 14 (1972), S. 33-58.
Dorn, Friedrich (Hrsg.): Mill am Meer. Hamburg: Fiktiv 1980.
Ebeling, Hans: Das Amt der Mill. Frankfurt am Main: Erfundener Verlag 1985.
Fuchs, Maria: Akten und Alltag. M\u00fcnchen: Fiktiv 1993.""",
    "Subject index": "Subject Index\n" + "\n".join(f"{entry}, {14 + 6 * number}" for number, entry in enumerate(
        ["Absence at the mill", "Archive", "Bridges", "Canals", "Clerks of the mill", "Dykes", "Ferries", "Granaries",
         "Harbours", "Inlets", "Mill", "Mill owners"])),
}


def pages_in_order(lab, query, **arguments):
    return [(match["filename"], match.get("pdf_page")) for match in lab.search(query, **arguments)["matches"]]


def reference_lists(lab):
    write_unicode_pdfs(lab, {
        "Offices.pdf": [PROSE, FIRST_REFERENCES, LATER_REFERENCES, BOOK_INDEX],
        "Lists only.pdf": [NUMBERED_REFERENCES, FILLER],
        **{f"{style}.pdf": [page, "One mill stood empty.\n" + FILLER] for style, page in OTHER_LISTS.items()},
        "Mill study.pdf": [FILLER, OTHER_LISTS["MLA"].replace("Mill", "Mill Study")],
        "港口.pdf": ["本章討論官僚制度如何影響港口的書記。" + "書記每日抄寫登記簿並等候指示。" * 20, CHINESE_REFERENCES],
    })
    lab.choose_and_scan()

    def check():
        found = lab.search("Brandvik bureaucracy")
        order = pages_in_order(lab, "Brandvik bureaucracy")
        assert order[0] == ("Offices.pdf", 1), f"the page that discusses the topic comes before lists: {order}"
        assert found["matching_books"] == 2 and ("Lists only.pdf", 1) in order, f"a list is lower, never hidden: {order}"
        assert set(order) == {("Offices.pdf", page) for page in range(1, 5)} | {("Lists only.pdf", 1)}, order
        offices = next(match for match in found["matches"] if match["filename"] == "Offices.pdf")
        assert offices["matching_pages"] == 4, f"lists still count as mentions: {offices}"
        assert pages_in_order(lab, "官僚制度")[0] == ("港口.pdf", 1), pages_in_order(lab, "官僚制度")
        # A reference or an index entry that is the best answer still comes first.
        assert pages_in_order(lab, "Brandvik 1987 Tidewater")[0] == ("Offices.pdf", 2)
        assert pages_in_order(lab, '"Quaystone Papers"') == [("Offices.pdf", 3)]
        assert pages_in_order(lab, "Quaymaster") == [("Offices.pdf", 4)]
        assert pages_in_order(lab, "Brandvik machines 1996") == [("Lists only.pdf", 1)]

        titled = lab.search("mill study", folder="Mill study.pdf")["matches"][0]
        assert titled["pdf_page"] == 2, f"a list that has the words is shown before a page that only shares the title: {titled}"
        for style in OTHER_LISTS:
            order = pages_in_order(lab, "mill", folder=f"{style}.pdf")
            assert order == [(f"{style}.pdf", 2), (f"{style}.pdf", 1)], f"{style} is a list: {order}"

    check()
    with sqlite3.connect(lab.profile / "library.sqlite") as index:
        mark_as_version(index, 14)
    lab.driver("open")
    check()
    print("PASS: reference lists and indexes in several styles rank below pages that discuss the topic, are never hidden,"
          " still answer a search for a reference, and are recognized in an upgraded index")


def pages_that_only_look_alike(lab):
    write_unicode_pdfs(lab, {f"{name}.pdf": [page, PROSE] for name, page in
                             (LOOKALIKES | {"Footnotes": FOOTNOTE_PAGE}).items()})
    lab.choose_and_scan()
    for name in ["Footnotes", *LOOKALIKES]:
        order = pages_in_order(lab, "Brandvik bureaucracy", folder=f"{name}.pdf")
        # Every page here repeats the words more often than the prose page, so only a wrong demotion puts it second.
        assert order[0] == (f"{name}.pdf", 1), f"{name} is not a reference list or index: {order}"
    print("PASS: a page heavy with footnotes, a chronology, contents, a data table, endnotes, a literature "
          "review, results and an interview keep their rank")


def common_words(lab):
    write_unicode_pdfs(lab, {
        "Grain.pdf": ["Grain prices doubled in the famine winter.", "Weights and measures were checked weekly."],
        "Tides.pdf": ["Measures of tides, never weights."],
    })
    lab.choose_and_scan()

    def names(query, **arguments):
        return [match["filename"] for match in lab.search(query, **arguments)["matches"]]

    found = lab.search("grain prices and famine")
    assert found["matching_books"] == 1 and "missing_word" not in found["matches"][0], found
    assert names("The famine of grain") == ["Grain.pdf"], "capitals make no difference"
    assert not names("grain or tides"), "the words that carry meaning still all have to match"
    partial = lab.search("grain and famine and medieval")
    assert partial["matching_books"] == 0 and partial["matches"][0]["missing_word"] == "medieval", partial
    assert names('"weights and measures"') == ["Grain.pdf"], "quoted words are never left out"
    assert names('"weights and measures" of the') == ["Grain.pdf"]
    assert names("and") == ["Grain.pdf"], "searched when nothing else is left"
    assert names("in the") == ["Grain.pdf"]
    print("PASS: common words are not required outside quotes, and are searched when nothing else is left")


def wordings_that_say_the_same(lab):
    """A wording that only repeats another one must not count as a second sign of relevance. The books score alike,
    and the one a repeated wording would lift sorts last by name."""
    water = {"Guide.pdf": ["Can you explain the water cycle?"]}
    write_unicode_pdfs(lab, {"Notes.pdf": ["Soil erosion accelerates after heavy rain."]} | water)
    lab.choose_and_scan()
    accents = Lab(lab.home / "accents")
    write_unicode_pdfs(accents, {"Notes.pdf": ["The café ledger lists every loaf."]} | water)
    accents.choose_and_scan()

    def results(library, query, *other_wordings):
        found = library.search(query, other_wordings=list(other_wordings))
        return found["matching_books"], found.get("partial_match_books"), [
            (match["filename"], match["matching_pages"], match.get("missing_word")) for match in found["matches"]]

    changed = {}
    for library, query, repeats in [
        (lab, "soil erosion", ["erosion soil", "the soil erosion", "Soil, EROSION", "sóil erosion"]),
        (accents, "Café ledger", ["ledger CAFE", "the cafe ledger"]),
    ]:
        expected = results(library, query, "water cycle")
        assert expected[0] == 2, expected
        for repeated in repeats:
            for others in [(repeated, "water cycle"), ("water cycle", repeated)]:
                found = results(library, query, *others)
                if found != expected:
                    changed[query, others] = found
    assert not changed, changed
    print("PASS: a wording that differs only in word order, case, accents or common words leaves the results alone")


def search_size(found):
    return len(json.dumps(found, ensure_ascii=False, separators=(",", ":")).encode())


def questions(lab):
    write_unicode_pdfs(lab, {
        "Erosion.pdf": ["An invented opening.", "Soil erosion accelerates after heavy rain."],
        "Water.pdf": ["Can you explain the water cycle?"],
        "Plates.pdf": ["Tectonic plates drift slowly.", "What the plates carry is named here: tectonic dust."],
        "Measures.pdf": ["Weights and measures were checked weekly.", "Measures of tides, never weights."],
        "Licences.pdf": ["Medieval licences were sold at the harbour."],
    })
    lab.choose_and_scan()
    for question, short in [
        ("Can you explain erosion?", "erosion"),
        ("What are tectonic plates?", "tectonic plates"),
        ("  COULD you   please describe the soil erosion ?", "the soil erosion"),
        ("Can you explain what soil erosion is?", "soil erosion"),
        ("Could you explain what tectonic plates are", "tectonic plates"),
        ('Can you explain "weights and measures"?', '"weights and measures"'),
        ("Can you describe medieval falconry licences?", "medieval falconry licences"),
    ]:
        assert lab.search(question) == lab.search(short), (question, lab.search(question), lab.search(short))
        assert lab.search(short)["matches"], short
    missing = lab.search("Can you describe medieval falconry licences?")
    assert missing["matching_books"] == 0 and missing["partial_match_books"] == 1, missing
    assert missing["matches"][0]["missing_word"] == "falconry", missing

    # One question, one call, against the best query ChatGPT could have sent.
    found, control = lab.search("Can you explain erosion?"), lab.search("erosion")
    assert search_size(found) <= min(search_size(control), 4500) and found.keys() == control.keys(), (found, control)
    first = found["matches"][0]
    assert (first["filename"], first["pdf_page"]) == ("Erosion.pdf", 2) and "accelerates" in first["excerpt"], found
    assert found["matching_books"] == 1 and "Water.pdf" not in str(found), found
    read = lab.invoke("read_passage", source_id=first["source_id"], page=first["pdf_page"])
    assert read["text"] == "Soil erosion accelerates after heavy rain." and read["source_id"] == first["source_id"]
    assert lab.check_quote(first["source_id"], "erosion accelerates")["pdf_pages"] == [2]
    print(f"PASS: a question finds what its subject finds, in one call of {search_size(found)} bytes")


# Filename, stored title and author of a book, and whether "What is history?" is its title.
QUESTION_TITLES = [
    ("What Is History", None, None, True),
    ("WHAT  is   history", None, None, True),
    ("What Is History_ And Other Essays", None, None, True),
    ("What Is History - Essays", None, None, True),
    ("What Is History \u2013 Essays", None, None, True),
    ("What Is History \u2014 Essays", None, None, True),
    ("Osterly - What Is History", None, None, True),
    ("What Is History", "An Unrelated Draft", None, True),
    ("Scan 1", "What Is History", None, True),
    ("Scan 2", "What Is History? And Other Essays", None, True),
    ("Scan 3", "What Is History: A Reader", None, True),
    ("Scan 4", "What Is History (Second Edition)", None, True),
    ("What Is History Teaching", None, None, False),
    ("What Is History-Making", None, None, False),
    ("What Is History_Making", None, None, False),
    ("Scan 5", "What Is History, Really", None, False),
    ("Asking What Is History", None, None, False),
    ("What Is", None, "History Osterly", False),
    ("What Is History/Scan 6", None, None, False),
]


# The same words in another order are no question, so they show what the whole question finds.
WHOLE_QUESTION = "history what is"


def title_among_unrelated_books(lab):
    title = "Lectures/What Is History.pdf"
    write_unicode_pdfs(lab, {f"Others/Volume {number}.pdf": [f"An invented history of harbour {number}."] for number in range(8)}
                       | {title: ["The lecturer answers slowly.", "Then the clerks reply."]}, authors={title: "Osterly"})
    lab.choose_and_scan()
    source_id = lab.source_ids("lecturer")[0]
    for filters in [{}, dict(folder="Lectures"), dict(author="Osterly"), dict(source_id=source_id)]:
        found = lab.search("What is history?", **filters)
        assert found == lab.search(WHOLE_QUESTION, **filters), (filters, found)
        assert found["matching_books"] == 1 and found["matches"][0]["filename"] == "What Is History.pdf", (filters, found)
    other_id = lab.source_ids("harbour")[0]
    for filters, count in [(dict(folder="Others"), 8), (dict(author="Volume"), 8), (dict(source_id=other_id), 1)]:
        found = lab.search("What is history?", **filters)
        assert found == lab.search("history", **filters) and found["matching_books"] == count, (filters, found)
    print("PASS: a complete title keeps its place before unrelated books, unless a filter leaves it out")


def titles_that_are_questions(lab):
    pages, titles, authors = {}, {}, {}
    for number, (filename, title, author, _) in enumerate(QUESTION_TITLES):
        path = f"Case {number:02}/{filename}.pdf"
        pages[path] = [f"The lecturer answers what is asked, volume {number}."]
        titles[path], authors[path] = title, author
        pages[f"Case {number:02}/Notes.pdf"] = [f"A history of the quay, part {number}. What is history to a clerk?"
                                                if number % 2 else f"A history of the quay, part {number}."]
    write_unicode_pdfs(lab, pages, titles=titles, authors=authors)
    lab.choose_and_scan()
    wrong = []
    for number, case in enumerate(QUESTION_TITLES):
        found, kept, shortened = [lab.search(query, folder=f"Case {number:02}/") for query in ["What is history?", WHOLE_QUESTION, "history"]]
        assert kept != shortened, case
        if found != (kept if case[-1] else shortened):
            wrong.append(case)
    assert not wrong, wrong
    print("PASS: a question that is a complete title, or ends where a subtitle starts, is searched whole")


def title_that_only_starts_alike(lab):
    write_unicode_pdfs(lab, {"What Is Soil Erosion.pdf": ["Rain carries sediment down slopes."],
                             "Notes.pdf": ["Soil is a living layer."]})
    lab.choose_and_scan()
    found = lab.search("What is soil?")
    assert found == lab.search("soil"), (found, lab.search("soil"))
    assert found["matching_books"] == 2 and "partial_match_books" not in found, found
    assert [match["filename"] for match in found["matches"]] == ["Notes.pdf", "What Is Soil Erosion.pdf"], found
    assert lab.search("What is soil erosion?") == lab.search("soil erosion what is"), "the complete title is kept"
    print("PASS: a title that goes on after the question does not keep it whole")


def closeness_agreement_and_depth(lab):
    """Each pair of books is alike but for one sign of relevance. The better book sorts last by name, so a tie fails."""
    words = FILLER.split()
    def spread(*terms):
        """The same filler with the terms far apart, so page length and word counts stay equal."""
        gap = len(words) // len(terms)
        return " ".join(" ".join([term, *words[place * gap:(place + 1) * gap]]) for place, term in enumerate(terms))
    write_unicode_pdfs(lab, {
        "Near/A apart.pdf": [spread("granary", "ledger").replace(". ", ".\n")],
        "Near/Z together.pdf": [("The granary ledger opened. " + FILLER.replace("\n", " ")).replace(". ", ".\n")],
        "Chinese/A apart.pdf": ["糧倉在河邊。\n" + "書記每日抄寫並等候指示。\n" * 8 + "帳簿已經遺失。"],
        "Chinese/Z together.pdf": ["書記每日抄寫並等候指示。\n" * 8 + "糧倉的帳簿已經遺失。\n河邊在。"],
        "Agree/A one wording.pdf": ["Famine and famine emptied the town.\n" + FILLER],
        "Agree/Z both wordings.pdf": ["Famine and dearth emptied the town.\n" + FILLER],
        "Agree/Other.pdf": ["Dearth and dearth emptied the town.\n" + FILLER],
        "Deep/A one page.pdf": ["Dredging dredging of the channel.\n" + FILLER, FILLER + "One.", FILLER + "Two."],
        "Deep/Z three pages.pdf": [f"Dredging dredging of the {place}.\n" + FILLER for place in ["canal", "basin", "inlet"]],
        "Focus/A passing mentions.pdf": [f"{FILLER}Lampreys were sold in {place}." for place in
                                         ["Aldport", "Brimsey", "Corrow", "Dunmere", "Eastholt", "Farrow"]],
        "Focus/Z about them.pdf": ["Lampreys: how lampreys feed, where lampreys spawn and why lampreys left."],
    })
    lab.choose_and_scan()

    def names(query, folder, **arguments):
        found = lab.search(query, folder=folder, **arguments)["matches"]
        return list(dict.fromkeys(match["filename"] for match in found))

    results = {
        "words close together": names("granary ledger", "Near/"),
        "Chinese words close together": names("糧倉 帳簿", "Chinese/"),
        "found by both wordings": names("famine", "Agree/", other_wordings=["dearth"]),
        "several strong pages": names("dredging", "Deep/"),
        "one page about it beats passing mentions": names("lampreys", "Focus/"),
    }
    wrong = {sign: order for sign, order in results.items() if not order or not order[0].startswith("Z ")}
    assert not wrong, wrong
    print("PASS: books rank higher when the words stand close together, several wordings agree or several pages are strong")


def excerpts(lab):
    answer = "The granary ledger shows that the clerks hid the shortage from the council."
    page = "The granary stood by the river.\n" + FILLER + answer + "\n" + FILLER
    write_unicode_pdfs(lab, {f"Book {number:02}.pdf": [page + f"Volume {name}."] for number, name in enumerate(
        ["ba", "con", "di", "ter", "mo", "ra", "li", "ven", "sta", "pro", "ne", "gu"])})
    lab.choose_and_scan()
    found = lab.search("granary ledger")
    size = len(json.dumps(found, ensure_ascii=False, separators=(",", ":")).encode())
    lengths = [len(match["excerpt"].encode()) for match in found["matches"]]
    assert size <= 4500 and len(lengths) == 6, (size, lengths)
    assert all(answer in " ".join(match["excerpt"].split()) for match in found["matches"][:3]), found["matches"][0]
    assert all("granary ledger" in match["excerpt"] for match in found["matches"]), "a short excerpt shows the best place too"
    assert min(lengths[:3]) > 500 and max(lengths[3:]) <= 160, f"more text where it is most likely to help: {lengths}"
    listed = 6 + len(found["other_books"])
    assert listed == found["matching_books"] == 12 or found["next_cursor"] == str(listed), "no book is left out silently"
    print(f"PASS: the first three excerpts hold the place where the words meet, the rest one line, in {size} bytes")


def main():
    with tempfile.TemporaryDirectory(dir=ROOT / ".build", prefix="ranking 測試 ") as workspace:
        tests = {"references": reference_lists, "lookalikes": pages_that_only_look_alike, "common words": common_words,
                 "same wordings": wordings_that_say_the_same, "questions": questions,
                 "title": title_among_unrelated_books, "titles": titles_that_are_questions, "partial title": title_that_only_starts_alike,
                 "signs": closeness_agreement_and_depth, "excerpts": excerpts}
        with ThreadPoolExecutor() as pool:
            started = {name: pool.submit(test, Lab(Path(workspace) / name)) for name, test in tests.items()}
        failures = {name: finished.exception() for name, finished in started.items() if finished.exception()}
        for name, failure in failures.items():
            print(f"FAIL {name}: {type(failure).__name__} {str(failure)[:900]}")
        assert not failures, list(failures)


if __name__ == "__main__":
    main()
