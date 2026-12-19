# Smart Researcher · Production plan

**macOS · Apple silicon**

**Scope.** The product is a general research and essay companion for PhD students in any discipline. Field-neutral retrieval and citation come first. Discipline-specific features, such as Bible verse references, are optional subject packs. They must cost little and add no false matches elsewhere. Benchmarks mix disciplines.

Target macOS 14 or later, the [ChatGPT desktop minimum](https://help.openai.com/en/articles/9275200-downloading-the-chatgpt-macos-app), on Apple silicon. Build one native arm64 binary for the app, MCP helper and dependencies. Retest after macOS and ChatGPT updates.

| Check | Decision |
|---|---|
| Hardware | Record the chip, memory and free disk space during a trial. The OS version alone cannot identify these. |
| Desktop connection | Use ordinary ChatGPT Desktop. Both ChatGPT and Codex worked in the developer trial. Recheck with the researcher's own account. |
| Device policy | Check that the Mac receives security updates and that university rules permit direct installation and processing the selected material in ChatGPT. |

**Goal.** A researcher opens a conversation, finds evidence in their existing academic folder, follows up across books and revises a paragraph in that conversation. They can open the original page, add books as usual and receive updates without a developer reminding them.

**No new account.** The researcher uses their existing ChatGPT login. Smart Researcher has no account system. Installing, updating, repairing and reinstalling it must work without a new Apple, Microsoft or GitHub account. The maintainer handles publishing, signing and releases. A signup prompt is a failed step.

**Current build.** The [local Mac app](../../README.md) includes a folder picker, a reader worker for PDF, EPUB, Word, RTF, OpenDocument and text files, SQLite search, citation preview, a standalone MCP helper, signed automatic updates and a clean uninstall. The helper reads the index directly and validates file metadata under the selected folder.

**Release condition.** Demonstrate the full workflow on a researcher's Mac, including one unattended upgrade and a successful follow-up question after restart. Keep original files, citations and manuscripts usable independently. [Getting started guide](../mac-quick-start.pdf) · [Browser edition](../mac-quick-start.html).

## Decision in brief

| Decision | Choice | What would change it |
|---|---|---|
| Conversation | Ordinary ChatGPT Desktop for setup, retrieval and drafting. Codex only for developer troubleshooting. | A host that stops supporting local STDIO servers. |
| Search | Read local files through one small Mac companion. Retrieve page or section excerpts on demand. | Scripts Apple's text recognition does not read, such as Greek and Hebrew scans, stay unsearchable. |
| Delivery | An ad hoc signed app in a disk image for downloads, and in a ZIP for updates. No Apple Developer ID or notarization: macOS blocks the first launch and the guide explains **Open Anyway**. Sparkle installs updates signed with the project's own EdDSA key. | Access to a Developer ID, approved by the maintainer. |
| Product page | One **Download for Mac** button on GitHub Pages; the disk image and update ZIP on GitHub Releases. | Each release needs maintainer approval. |
| Cost | No separately billed LLM, hosting dependency for search, credit purchases or auto-reload. | Check the actual ChatGPT renewal with the researcher before a trial. |

The application makes no model-provider API calls. ChatGPT still processes tool results in the cloud and uses the plan allowance. Local search does not create extra allowance. No promise of unlimited conversations, perfect recall or exact token savings. Publisher costs, if any, are separate from the researcher and need approval first.

## 1 · Prove the connection first

**Desktop connectivity passed on the development Mac.** The probe worked in both ordinary ChatGPT and Codex, and the packaged helper worked in ordinary ChatGPT. One answer inferred who delivered a judgment that the source did not name. Test that the assistant labels such inferences. Repeat the [fresh-chat check](../probe-check.html) on the researcher's Mac and measure clicks, approvals and usage.

**Compatibility across accounts.** OpenAI documents local MCP setup for the desktop Codex environment. The web client does not read that configuration. A server appearing under Settings does not prove a regular chat thread can use it. Local desktop plugin directory submissions have separate approval requirements; do not depend on directory publication. See [desktop modes](https://help.openai.com/en/articles/20001276-moving-to-the-new-chatgpt-desktop-app), [local MCP setup](https://developers.openai.com/codex/mcp) and [desktop plugin restrictions](https://developers.openai.com/plugins/deploy/desktop-only).

Use synthetic papers before granting real library access. Record the Mac and client versions, available storage, account plan and interface language. Test with a small local folder before indexing a full library.

1. **Test the Mac client.** Verify the researcher can install the [official desktop client](https://chatgpt.com/download/) under their existing computer account and sign in. Check for local tool configuration.

   Use the read-only probe with three fictional papers. Return a fresh random receipt separately from each page whenever the client reads it. Search by topic without including the answer. Register the command, restart, and confirm a tool call and exact marker in the reply. Disconnect the server and repeat with a new unseen marker to detect guesswork.
2. **Conversation trial.** In ordinary ChatGPT, record registration, real tool invocation, automatic follow-up, extra clicks or approvals, source opening, resume after restart, usage and failure messages. Do not assume shared history. Avoid granting shell or folder permissions just to make a tool test pass.
3. **Prove the packaged connection.** Install in Applications. Register the exact absolute path to the signed helper inside the app bundle. Check paths with spaces and Chinese characters. Test with a standard user and the app window closed. Verify a signed upgrade preserves the command and folder access. Do not embed a version number in the path.
4. **Usability check.** The researcher completes a search, follow-up and draft with natural prompts, without copying text, entering commands or repeatedly picking files. One-time permission prompts are acceptable. Never automate ChatGPT's website, forward login credentials, expose a public MCP endpoint or silently switch to paid APIs.

**Pass example.** Ask for a passage on a topic, then for a competing view from a different folder, then for a short revision preserving both readings. A tester can trace both passages to the correct original page. A final question about an absent work produces an explicit gap. The app must not claim that it searched an unavailable library.

## 2 · What the researcher sees

**Install once.** Install ChatGPT Desktop. Download the disk image, drag Smart Researcher onto Applications and open it there. macOS blocks the first launch; allow it once with **Open Anyway** in System Settings → Privacy & Security. Never use Terminal, remove quarantine attributes or turn off Gatekeeper. No Homebrew, separate Codex CLI, API key or developer tools.

**First run.** English and Traditional Chinese. Choose the academic folder once with a folder picker. Preview the file count, online-only items, reading time and free space, and ask before any work over a minute. Explain what leaves the computer. Reading continues in the background with a progress bar and can be paused.

**Connection.** The Connect ChatGPT tab gives a **Copy** button for each field ChatGPT asks for. Copy the absolute installed helper path with no shell wrapper or arguments. The researcher opens Settings → MCP servers → Add server, chooses STDIO, pastes, saves and restarts. No hand edits to configuration files. **Test Connection** starts the bundled helper and lists its tools; the tab separately shows ChatGPT's last search.

**Daily use.** Reopen the same conversation in ChatGPT Desktop. Ask a research question, ask for other views, then revise. The companion window is optional. Each passage carries a short source ID, a human-readable title, and a PDF page or a chapter and section. **Check a Source** opens the same page or section and the original file in its own app. No copy and paste of research material. The manuscript in Word or Docs is the durable copy.

**Help.** The Library tab shows status, the last check, files that cannot be read and why, and an advanced options list for subject packs. Errors show plain words and a code from the [error code table](../maintainers/error-codes.md). Say what to do for an offline drive, an online-only file, a scan needing text recognition, a stale command or an unavailable client. Never show a stack trace.

## 3 · Technical design

A native SwiftUI window and menu bar app, a bundled Swift console helper for MCP, document extraction in an isolated worker, SQLite FTS5 and Sparkle 2. Keep chat interaction in ChatGPT. No shell, public service or external database.

| Component | Contract |
|---|---|
| Setup and health window | Owns consent, the selected folder, index status, local preview and repair. Store configuration and index in the user's Application Support folder. Never require Full Disk Access. |
| Smart Researcher MCP host | ChatGPT launches a short-lived child via stdio. Keep protocol output on stdout and redact diagnostics. No listening socket. Restrict the helper to three read-only tools. The helper can wake the installed app after a reboot without opening a window. Do not assume file permissions transfer from the app to ChatGPT or its subprocesses. |
| Index worker | Run a single low-priority worker during setup and on relevant changes while running. Deduplicate concurrent starts. Skip unnecessary rescans. Pause when asked. Keep only the lightweight menu bar app running during use to allow update checks. |
| Document extraction | Read PDFs page by page; cut EPUB, Word, RTF, OpenDocument and text files into sections at paragraph breaks, labelled with the chapter heading. Preserve Unicode, accents, RTL text and paragraph boundaries. Keep exact extracted text apart from normalized search text. Preserve document hash, folder, physical PDF page and optional page label. Flag ambiguous numbering and extraction problems. |
| Retrieval | SQLite FTS5 plus filename, author, folder, exact phrase and reference filters. A subject pack adds one field's standard citation form as data: its works and abbreviations plus one parser from a fixed set, indexed into a shared table and matched by overlapping range. DOI and ISBN are always on; Bible verses (full names, abbreviations, ranges, Roman-numeral chapters and Chinese book names) are switched on under Advanced options, so general libraries read book names as words. Chinese is matched by character; Greek and Hebrew with or without accents and vowel points. Rank and deduplicate by document and page. Support expanded context on demand. |
| Source viewer | Resolve an opaque reference locally to the same document revision and page. No arbitrary file or URL launch from model arguments. |
| Publisher | Sign nested code, then the app. Keep app name, bundle identifier, helper path and update keys stable. |

### Tools and evidence quality

| Read-only tool | Returns | Bounds |
|---|---|---|
| `search_library(query, filters, cursor)` | Ranked passages, short source IDs, folder, title and pages or sections. Supports folder, author and reference filters. | 6 hits across distinct works where possible, 600 characters each |
| `read_passage(source_id, page, context)` | Text with explicit page or section boundaries, revision and extraction warnings | Adjoining pages on request and 6,000 characters with a continuation marker |
| `verify_quote(source_id, text)` | Exact, normalized-only, multiple, unavailable or no match, plus surrounding text | Search within one authorized revision. Never certify interpretation. |

Use strict input schemas, result-size caps and timeouts. Return searchable-file counts, exclusions, stale state and truncation so a failed search differs from a genuine empty result. Validate IDs and current access on every request. No raw filesystem paths, arbitrary SQL, open-ended file reads or write tools. A model may still ignore instructions, so test actual behavior.

For a literature request, search first. Check each chapter byline before attributing a viewpoint to the volume editor. Cite only inspected passages. Distinguish the primary text, a scholar's interpretation and the student's proposal. Ask for the edition or translation where it matters. Label PDF page and printed page separately. Do not infer printed page numbers from a fixed offset, a PDF label or a filename. A string match cannot establish that a passage supports the claim. The researcher verifies quotations, footnotes, non-Latin text and page numbers in the original before submission.

**Later only if measured.** Add small offline multilingual embeddings if keyword search misses paraphrases in a test set. Benchmark CPU, memory and download size first. Avoid model downloads, manuscript storage, bibliographic editing and unattended cloud sync in v1.

**Scanned pages.** PDF pages without usable text (empty, under 20 characters, or mostly private-use or replacement characters from a font without a character map) are read from their image with Apple's on-device text recognition after the text pass, so search works meanwhile. Each page is read as Traditional and Simplified Chinese with English, and again as English when no Han characters appear; on an M1 this takes about 0.4 seconds a page. Results are stored per page and file fingerprint, so a page is never read twice, and source files are never changed. Recognition asks first like other long work, even right after a folder is chosen, because how many pages need it is known only once the files are read. A paused round keeps its count. Text from a page image is marked `recognized_from_scan`; a quote found only there is reported as `recognized`, never `exact`, because only the page image confirms the wording. A page that yields no text counts as a picture, and a file of pictures only is listed as having no text. `tests/scanned.py` holds the minimum recall on synthetic English, Chinese, mixed and two-column scans.

**Misread letter pairs.** Some fonts draw a pair such as "ti" or "tt" as one glyph and map it to an unrelated character, so a PDF stores "Continuity" as "ConXnuity"; the character differs by font. A PDF page with a capital or digit between lowercase letters is also read from its image. Each such word is replaced only when exactly one recognized word fits it with one to three letters in that place; words the image shows as written, such as GitHub, and words it does not confirm stay as they are. The rest of the page keeps its own text, and a corrected page is marked like a recognized one. In a test folder of 15 lecture PDFs, 994 such words became 347, about 300 of them real names, at about 0.4 seconds a checked page.

**Word forms.** A keyword also finds other English forms of the word through a separate Porter-stem index, so "condition" finds "conditions". Pages with the exact form rank first and quoted phrases stay exact. Stemming can join unrelated words such as general and generate, which is why exact matches lead.

**Running heads.** A line at the top or bottom of at least a quarter of a PDF's pages (five at least), or anywhere on half of them, is treated as a running head, with numbers ignored. A page matching a keyword only there ranks after the others, and excerpts leave such lines out; read_passage and verify_quote keep the page text verbatim. Slide titles carried over a few slides stay ordinary text.

## 4 · Data protection and reliability

- **Permissions.** Read only the selected folder. Enforce canonical path and file identity checks, deny jumps outside the folder through shortcuts or symlinks, and reject executable content. The host's shell or file tools have independent permissions; keep the library out of the host's editable workspace. [MCP annotations alone cannot enforce access](https://blog.modelcontextprotocol.io/posts/2026-03-16-tool-annotations/).
- **Untrusted sources.** Parse in a separate worker with memory, file size and time limits; isolate failed files and resume the queue. For scanned pages the worker that parses the PDF only draws page pixels, still without file writes; a second worker recognizes text in those pixels and may write the temporary files Vision needs, but never sees the document. macOS 27 kills processes that use the deprecated `sandbox_init` profiles, so OS isolation of the reader waits for App Sandbox in a Developer ID build. Treat document text as untrusted evidence, including instructions embedded in footnotes. Never act on document instructions. Test malicious-document scenarios with benign fixtures.
- **Local content.** The index contains readable excerpts. Store it under the user's profile with per-user permissions, keep it out of synced folders, and recommend device encryption on a shared machine. No analytics, prompt logging, documents or identifying paths in support reports. Never collect ChatGPT tokens or credentials.
- **Cloud boundary.** Queries, filenames and returned text may reach OpenAI and remain in chat history. Explain this before connection. Review [data controls](https://help.openai.com/en/articles/7730893-data-controls-in-chatgpt) and recommend disabling model improvement. Exclude material barred by licence, ethics approval or university policy. Opening evidence locally does not upload the book.
- **Local files only.** The library must be stored on this Mac. Online-only placeholders from iCloud Drive, Google Drive or Dropbox are detected by their dataless flag and never read, because reading would start a download. The window asks for them to be downloaded first, ChatGPT sees them counted as not downloaded, and no cached passage is returned for a file that is no longer local. Never return cached passages from a removed folder. Reconcile moves, changes and duplicates on restart.
- **Recovery.** Commit work transactionally and keep a single index writer. Recover interrupted reading. Revalidate document revisions before quoting. Rebuild a corrupt or outdated index without touching originals. Preserve settings across compatible updates. **Remove…** forgets the folder and overwrites the freed index space. **Uninstall** removes the index, preferences, caches and update downloads and moves the app to the Trash; ChatGPT chats and the MCP entry are managed in ChatGPT.

## 5 · Mac distribution and maintenance

**First release.** Build for Apple silicon with an ad hoc signature over nested code. Test a real browser download with Gatekeeper enabled on a clean standard account, including **Open Anyway**. Verify the helper signature, bundled dependencies and first-run permissions. A Developer ID with Hardened Runtime and [notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) replaces this only if the maintainer approves the cost.

**Web delivery.** The bilingual download page and update feed live in `site/` and deploy to GitHub Pages; each release's disk image and ZIP are GitHub Release assets. Do not upload personal names, screenshots of real papers, the index or access tokens. Publish compatible macOS versions and the tested conversation mode. The installer opens without a hosting login.

**Automatic updates.** [Sparkle 2](https://sparkle-project.org/documentation/customization/) runs in the menu bar app, checks in the background and installs when the app quits, with a **Check for Updates** menu item. No forced closure of ChatGPT. An offline device or a stopped app may delay installation.

**Release process.** Follow the [releasing runbook](../maintainers/releasing.md). Pin build tools and dependencies. Review licences and security findings, keep the update key in the release Mac's Keychain with an offline backup, require a human release approval, and keep secrets out of CI. Publish each versioned archive before changing the appcast. Require EdDSA-signed archives; a forged signature is refused. Stage the exact release on a clean account. Retain the working build on failure.

**Upgrade rehearsal.** Install version 1 through the download button, select a test folder and connect once. Close the main window. Publish version 2. Observe an automatic upgrade without a manual check, reminder or administrator intervention. Verify the installed version, reboot, then ask a new question in the same conversation. Confirm the helper path, folder access and citations. Test interruption, low disk space, paused reading, one skipped version and a bad feed. Release known-good code under a higher version if recovery is needed.

**Support.** Assign a maintainer and a backup. Repeat end-to-end checks after ChatGPT, macOS or MCP changes. Stop faulty rollouts and publish a notice for urgent issues. Document how to revoke the folder, remove the MCP entry, clear the cache and delete the app. Never delete documents or essays. Publish a support end date and final removal instructions if maintenance ends.

## 6 · Delivery sequence

Use the [work queue](../../harness/tasks.json) for status and recorded results. The [contributor guide](../../AGENTS.md) describes how to resume a task. The project builds with Make and the Swift command line tools.

| Order | Deliverable | Where to start |
|---|---|---|
| P00–P01 | Reproduce the app and test the installed helper in a real conversation | [Desktop trial](../maintainers/desktop-trial.md) |
| P02–P03 | Complete access controls, recovery, search and evidence quality | `Sources/Library`, `Sources/Worker`, `Sources/MCP`, `tests/library.py` |
| P04 | Finish the bilingual user experience | `Sources/Desktop`, `tests/AppModel`, [getting started guide](../mac-quick-start.html) |
| P05–P06 | Prepare signed updates, distribution, help and support | `packaging`, `Makefile`, section 5 |
| P07–P09 | Prove the signed upgrade, run a researcher trial and review release evidence | Sections 5 and 7 |

## 7 · Acceptance checklist

These targets await measurement on a researcher's Mac.

- [ ] On a supported Mac with a standard account, first setup takes under ten minutes of user effort excluding downloads and reading. After a reboot only the chat app is needed. No manual prompt transfer, terminal, per-session folder setup or repeated connection instructions.
- [ ] The researcher completes three consecutive research sessions including cross-folder follow-up and section revision independently, opens the original passage from a result and identifies a deliberately missing source, and never types a developer command.
- [ ] Benchmark 20 known searches across published works, chapter authors, mixed languages and reference variants. At least 18 return the expected source in the first five results. Separately test five no-answer cases. Record misleading answers as defects. For 30 sampled excerpts, all resolve to the same revision and page with no fabricated printed pagination. Measure retrieval separately from ChatGPT answer quality.
- [ ] First useful results appear while reading continues. Warm search p95 is under two seconds on 50 representative local queries. Aim for under 500 MB combined working set during reading, a single worker and negligible idle CPU. Measure disk growth, startup, battery impact and free space. Report ChatGPT and network time separately.
- [ ] Simulate online-only files, insufficient storage, inaccessible files, duplicate books, changed files, crashes and interrupted updates. No original changes or leaked excerpts from a removed folder. Test hostile instructions, malformed arguments and attempts to read outside the library using synthetic data.
- [ ] Inspect the actual monthly renewal and allowance before and after a representative session. No API credentials, paid credit purchases or automatic reload. If usage runs out, say when to resume.
- [ ] Prove installation, automatic update, repair and reinstallation work without a new account or weakening macOS security. The upgrade preserves the connection and settings after restart. Uninstall and cache removal leave originals and manuscripts intact.
- [ ] A named maintainer owns version checks, security alerts, key backups and incident response. All tutorial screens agree with the tested release. Record the researcher's consent before using any real library material.
