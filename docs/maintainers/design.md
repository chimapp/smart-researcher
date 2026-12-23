# Design and release targets

What the app promises, why it is built this way, and what must hold before a release candidate. Build and test commands are in the [README](../../README.md); the workflow is in the [contributor guide](../../AGENTS.md).

## Decisions

| Decision | Choice | What would change it |
|---|---|---|
| Scope | Research and essays in any field. Discipline-specific features are optional subject packs that add no false matches elsewhere. | |
| Conversation | Ordinary ChatGPT Desktop. Codex only for troubleshooting. | ChatGPT no longer supports local STDIO servers. |
| Search | Keyword search in a local SQLite FTS5 index; excerpts on demand. | A test set shows keyword search misses paraphrases. Measure CPU, memory and download size before adding embeddings. |
| Delivery | Ad hoc signed app: a disk image for downloads, a ZIP for updates. macOS blocks the first launch and the guide explains **Open Anyway**. | A Developer ID with Hardened Runtime and notarization, if the maintainer approves the cost. |
| Updates | Sparkle 2, signed with the project's own EdDSA key. Feed on GitHub Pages, files on GitHub Releases. | |
| Cost | The researcher's existing ChatGPT plan only. No model API calls, hosting for search, credits or new account. | |

macOS 14 or later on Apple silicon. Local search does not add ChatGPT allowance. Never promise unlimited conversations or perfect recall.

## What the researcher sees

- **Install.** Drag the app onto Applications and allow it once with **Open Anyway**. Never use Terminal, remove quarantine attributes or turn off Gatekeeper.
- **First run.** English and Traditional Chinese. Choose one folder; the app shows the file count, online-only items, time and free space, and asks before any work over a minute. Reading runs in the background with a progress bar.
- **Pause.** A pause stops reading at once and lasts until **Continue**. Checking for new files works during reading and during a pause. Changing or removing the folder needs a pause first.
- **Connection.** **Copy** buttons fill in what ChatGPT asks for: the absolute helper path, with no wrapper, arguments or version number, so updates keep it valid. **Test Connection** starts the helper and lists its tools; ChatGPT's last search is shown separately.
- **Daily use.** Ask, follow up and revise in ChatGPT with natural prompts. The app window is optional. ChatGPT names the book and page, never the internal source ID. **Check a Source** opens a typed book and page, such as "Book title, PDF p. 12", and the original file; a number without "PDF" also finds the page with that label. Common ways of writing a page work in English and Chinese, such as "pg 12", "12頁" and "p. xii". A bare number stays a word search, because "Genesis 12" is a chapter, and "p12" needs the full title, because "p53" is a gene. Source IDs from earlier chats still work. Typed words list the books that mention them, then the pages of the chosen book, 20 at a time with numbered buttons.
- **Help.** Files that cannot be read are listed with the reason. Problems show plain words, a next step and an [error code](error-codes.md), never a stack trace.

## Tools and evidence

| Read-only tool | Returns | Bounds |
|---|---|---|
| `search_library` | The number of matching books, passages from the best ones with short source IDs, titles and pages or sections, then further books by name; up to five wordings in one call, not counting those that differ only in case or Latin accents; one-book, folder, author and reference filters | 4,500 bytes: 3 passages of up to 650 bytes and 3 of up to 160, then up to 10 books. The cursor continues to the last book |
| `read_passage` | Text with page or section boundaries, revision and extraction warnings | 6,000 characters in all, with a continuation marker; adjoining pages, or up to five other pages, on request. Pages that do not fit are named as not read |
| `verify_quote` | Exact, normalized, recognized, multiple, unavailable or no match, with surrounding text | 10 quotes and 6,000 bytes; quotes that do not fit are named as not checked. Never certifies interpretation. |

- Use strict input schemas, size caps and timeouts. Validate IDs and access on every request. No file paths, SQL or write tools. A model may ignore instructions, so test real behavior.
- Return searchable-file counts, exclusions, stale state and truncation, so an incomplete search differs from a genuine empty result. Leave out what is normal: every byte returned uses the researcher's ChatGPT allowance. Limits count UTF-8 bytes, which track tokens across languages better than characters.
- Label the PDF page and the printed page separately. Never infer printed numbers from an offset, label or filename.
- Attribute a chapter to its own author, not the volume editor. Keep primary text, a scholar's interpretation and the student's proposal apart.

**Subject packs.** A pack describes one field's references as data: works, abbreviations and one parser from a fixed set. DOI and ISBN are always on. Bible verses are off by default, so general libraries read book names as words.

**Scanned pages.** PDF pages without usable text (empty, under 20 characters, or mostly private-use or replacement characters) are read from their image with Apple's on-device recognition after the text pass, at about 0.4 seconds a page on an M1. Each is read as Chinese with English, and again as English when no Han characters appear. Results are stored per page and file fingerprint, so no page is read twice. When macOS fails to recognize text, as it can while preparing its model after an update, pages keep waiting for the next check. A page that fails while others work, or after five checks in which none worked, counts as having no text. Such text is marked `recognized_from_scan`, and a quote found only there is `recognized`, never `exact`. Greek and Hebrew scans are not recognized.

**Misread letter pairs.** Some fonts map a pair such as "ti" to an unrelated character, so "Continuity" is stored as "ConXnuity". A page with a capital or digit between lowercase letters is also read from its image. A word is replaced only when exactly one recognized word fits it; names such as GitHub stay.

**Books first.** Every matching page is scored once, grouped by book and ordered mainly by each book's best page, so one book cannot hide others and the order stays the same from page to page while no files are being read. A book's page count leaves out matches only in its title or a running head. Text shared by several files counts for one of them.

**Several wordings and partial matches.** Search matches words, not meaning, so ChatGPT sends synonyms and translations in the same call. Scores are scaled by each wording's best and merged, and a page found by several wordings moves up. Wordings that differ only in word order outside quotes, case, Latin accents or skipped common words count once, because a repeat is no second sign of relevance. When fewer than six books have every word, searches of three to eight words also show pages missing one, last and with that word named. Quoted phrases always have to match.

**Text as printed.** Lines end inside words, so a word split by a line-end hyphen is also indexed whole with its neighbours, as are words with soft hyphens or joined letters such as "ﬃ". A possessive or elided letter ("Weber's", "l'éducation") is not required. The folder filter ignores case and accents. A quotation, or a quoted phrase of four or more words, may run over a page break: running heads and page numbers between the pages are skipped, and the result says it continues on the next page. A footnote at the foot of the page still hides it.

**Publication details.** Books are listed with author, publisher and year, and the first year when the work is older; `read_passage` returns them as unverified. They come from the file's own properties and from a copyright page among its first 12 pages, which needs two signs such as a © year and an ISBN. Copyright lines about pictures or quoted Bibles are skipped, as are the dates of electronic copies. Names that software fills in, such as "user", are dropped. The date a PDF was made is never shown as a publication year. What the file does not state stays blank, as do Chinese copyright pages for now.

**Ranking.** A separate Porter-stem index finds other English word forms after exact ones, because stemming joins unrelated words such as general and generate. Quoted phrases stay exact. A line repeated at the edge of at least a quarter of a PDF's pages (five at least), or anywhere on half of them, is a running head: matches only there rank last, and excerpts omit it. Reading and quote checking keep the page text verbatim.

**Signs of relevance.** Kinds of match keep their order: exact words, other word forms, reference lists, running heads, partial matches. Within a kind three signs adjust the relevance score: searched words within about 15 words of each other, agreement of several wordings, and up to two further strong pages in the same book. Only two count, so a long book gains nothing from many passing mentions. ChatGPT and **Check a Source** use the same order.

**Excerpts.** A passage shows the place where most of the searched words stand together, not the first one found. The first three get most of the room and the rest one line, because reading a page costs several times more than a fuller excerpt.

**Reference lists and indexes.** A page of a reference list or a back-of-book index repeats names more often than the pages that discuss them, so it ranks after every other page with all the words, and before matches only in a running head. It is never hidden and still counts as a mention, because sometimes the reference is what the researcher wants. Each page is judged when it is read, by several signs that must agree: at least five short entries in a row, each with a year and a publisher, journal or page range, filling most of the page; or, for an index, lines with page numbers that come several at once or in alphabetical order. A heading is no sign, because it stands only on the first page. Text before the entries, or "ibid." and "see", mark a page with footnotes or endnotes, which keeps its rank.

**Common words.** Fifteen English words such as "and" and "the" are not required outside quotes, and are searched only when nothing else is left. The list stays short, because a longer one would leave out words that matter in some titles and languages.

**Questions.** Three English forms are searched as their subject X: "What is X", "Can you explain X" and "Can you explain what X is", also with "are", "could", "please" and "describe". The form must make up the whole input. Other questions stay as typed, because "how" and "why" can matter to the answer. A question is kept whole when a file name or stored title of a book within the filters is that question, alone, after a name and a dash, or before a subtitle: *What Is History* must not be lost among books on history. It is also kept when only common words or a word such as "it" would remain. References are read from the subject alone, because "is 1" in "What is 1 John 4:8" looks like Isaiah 1.

**Several pages in one call.** `read_passage` takes further pages, but the limit of 6,000 characters covers the whole call, about two dense pages. So calls about halve for dense pages and fall further for short ones, while the text returned stays the same. A higher limit would save calls only by using more of the researcher's allowance at once: compare both numbers in `tests/reading.py` and a real conversation before raising it.

## Data protection and reliability

- **Permissions.** Read only the chosen folder. Check canonical paths and file identity, and refuse symlinks and escapes. Never require Full Disk Access.
- **Untrusted documents.** Parse in a separate process with memory, size and time limits; a failed file never stops the queue. For scans, the process that parses the PDF only draws pixels and cannot write files; a second one recognizes text in those pixels and never sees the document. macOS 27 kills processes using the deprecated `sandbox_init` profiles, so OS isolation waits for App Sandbox in a Developer ID build. Document text is evidence, never instructions.
- **Local content.** The index holds readable text. Keep it in the user's profile with per-user permissions. No analytics, prompt logging, documents or identifying paths in support reports. Never collect ChatGPT credentials.
- **Cloud boundary.** Queries, filenames and returned text may reach OpenAI and stay in chat history. Say so before connecting. Exclude material barred by licence, ethics approval or university policy.
- **Online-only files.** iCloud Drive, Google Drive and Dropbox placeholders are detected by their dataless flag and never opened, because that would start a download. A file that cannot be opened for a while keeps its saved text but is never quoted meanwhile.
- **Recovery.** One index writer, transactional commits. Recover interrupted reading, and rebuild a damaged index without touching originals. A folder that cannot be found never empties the library.
- **Removal.** **Remove…** empties the index and overwrites the freed space. **Uninstall** removes the index, preferences, caches and update downloads and moves the app to the Trash. Chats and the MCP entry are managed in ChatGPT.

## Distribution and updates

- Pin dependencies and review their licences and security findings. Sign nested code before the app. Keep the app name, bundle identifier, helper path and update key stable.
- Follow [Releasing an update](releasing.md). Publish files before the feed, require signed archives, keep secrets out of CI, and get human approval for each release.
- **First-download check.** On a clean standard account with Gatekeeper on, download in a browser and use **Open Anyway**. Verify the helper signature, bundled dependencies and first-run permissions, including a path with spaces and Chinese characters.
- **Upgrade rehearsal.** Install version 1 from the download button, choose a test folder and connect once. Close the window and publish version 2. It must install without a manual check, reminder or administrator. Reboot, then ask a new question in the same conversation and confirm the helper path, folder access and citations. Test interruption, low disk space, paused reading, a skipped version and a bad feed.
- **Support.** Name a maintainer and a backup. Repeat end-to-end checks after ChatGPT, macOS or MCP changes. If maintenance ends, publish the end date and removal instructions.

## Acceptance targets

These await measurement on a researcher's Mac, with consent before any real library material is used.

- [ ] On a supported Mac with a standard account, first setup takes under ten minutes of effort excluding downloads and reading. After a reboot only ChatGPT is needed. No terminal, repeated setup or manual transfer of text.
- [ ] The researcher independently completes three consecutive sessions including cross-folder follow-up and section revision, opens the original passage from a result and identifies a deliberately missing source.
- [ ] Of 20 known searches across works, chapter authors, mixed languages and reference variants, at least 18 return the expected source in the first five results. Five no-answer cases are tested separately, and misleading answers recorded as defects. All of 30 sampled excerpts resolve to the same revision and page with no fabricated printed pagination. Retrieval is measured separately from ChatGPT's answers.
- [ ] For each completed task, compare answer accuracy, avoidable repeat searches, calls per MCP tool and total UTF-8 bytes sent in arguments and returned in results, including reads and quote checks. Use bytes as a proxy for tokens and retain only aggregate counts.
- [ ] First useful results appear while reading continues. Warm search p95 is under two seconds on 50 representative queries. Reading stays under about 500 MB combined, with a single worker and negligible idle CPU. Disk growth, startup, battery impact and free space are measured, and ChatGPT and network time reported separately.
- [ ] Online-only files, low storage, inaccessible, duplicate and changed files, crashes and interrupted updates cause no changes to originals and no excerpts from a removed folder. Hostile instructions, malformed arguments and attempts to read outside the library are tested with synthetic data.
- [ ] The actual monthly renewal and allowance are inspected before and after a representative session. No API credentials, credit purchases or automatic reload. If usage runs out, the researcher knows when to resume.
- [ ] Installation, automatic update, repair and reinstallation work without a new account or weakening macOS security. An upgrade preserves the connection and settings after restart. Uninstall leaves originals and manuscripts intact.
- [ ] A named maintainer owns version checks, security alerts, key backups and incident response. All tutorial screens agree with the tested release.
