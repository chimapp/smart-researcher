<img src="site/icon.png" width="128" alt="Smart Researcher icon">

# Smart Researcher

[![CI](https://github.com/chimapp/smart-researcher/actions/workflows/ci.yml/badge.svg)](https://github.com/chimapp/smart-researcher/actions/workflows/ci.yml)

Link your academic library with ChatGPT.

Smart Researcher is a free Mac app for researchers. Ask about your books in ordinary ChatGPT for desktop, and every answer shows the PDF page or chapter it came from, so you can check it before you cite. Your files stay on your Mac. It uses your existing ChatGPT plan: no account, API key or extra subscription.

**[Download for Mac](https://github.com/chimapp/smart-researcher/releases/latest/download/Smart-Researcher.dmg)** · [Website](https://chimapp.github.io/smart-researcher/) · [How to use (PDF, English and 繁體中文)](docs/mac-quick-start.pdf)

## Preview

[![Library tab](site/screens/library-en.png)](site/screens/library-en.png)

[![Connect ChatGPT tab](site/screens/connect-en.png)](site/screens/connect-en.png)

[![Check a Source tab](site/screens/check-en.png)](site/screens/check-en.png)

Screens use fictional books. Every screen is also available in Traditional Chinese.

## What it does

- **Searches your academic folder**: PDF, EPUB, Word, RTF, OpenDocument and text files, including Chinese, Greek and Hebrew text.
- **Lists every book that mentions your topic**, with the best passages first, in ChatGPT or in the app.
- **Cites to the page**: answers name the file, the physical PDF page or the chapter and section.
- **Checks quotes word for word** against the original and says exactly what differs.
- **Finds references** such as DOIs and ISBNs. Optional subject packs add more; the Bible pack finds verses however they are written.
- **Keeps itself up to date**: new files are added by themselves, and app updates install when you quit.

## Installation

Requires an Apple silicon Mac with macOS 14 or later and [ChatGPT for desktop](https://chatgpt.com/download/).

1. [Download Smart-Researcher.dmg](https://github.com/chimapp/smart-researcher/releases/latest/download/Smart-Researcher.dmg), open it and drag **Smart Researcher** onto **Applications**.
2. Open Smart Researcher from **Applications**. macOS blocks it the first time, because the app isn't registered with Apple. Click **Done**.
3. Open **System Settings → Privacy & Security**, scroll down to **Security** and click **Open Anyway**.
4. Click **Open Anyway** again and enter your Mac password.

You only do this once. The [guide](https://chimapp.github.io/smart-researcher/getting-started.pdf) shows each screen.

## Using Smart Researcher

The [guide](docs/mac-quick-start.pdf) shows every step with pictures: choose your academic folder, connect ChatGPT with the app's **Copy** buttons, then ask in a new chat, for example:

> Search my Academic Folder for two views on [your topic]. Quote each with author, title and page or chapter.

To uninstall, delete `smart_researcher` in ChatGPT under **Settings → Plugins → MCPs**, then choose **Smart Researcher → Uninstall Smart Researcher…**. It removes everything it saved and moves itself to the Trash. Your files are never touched.

## How it works

- **Reads** the chosen folder with PDFKit in a separate process and keeps a SQLite FTS5 index in your Application Support folder, readable only by you. Scanned pages, and words a PDF's font stored with the wrong letters, are read with Apple's on-device text recognition, and results from them are marked so ChatGPT asks you to check the page.
- **Connects** through a local MCP helper that ChatGPT for desktop starts over STDIO. It offers three read-only tools: `search_library`, `read_passage` and `verify_quote`. There is no server, account or remote search service.
- **Cites** the same file revision and physical page it read. Printed page numbers are never guessed.
- **Updates** with [Sparkle](https://sparkle-project.org), signed with the project's own key.

Passages ChatGPT reads are sent to ChatGPT and can stay in your chat history, so choose a folder you are allowed to use with it.

<details>
<summary>Details</summary>

- **Search.** Keyword ranking with exact phrases in double quotes, folder and author filters, and up to six results with a flag when more exist. Chinese and Japanese match character by character; Greek, Hebrew and other scripts match with or without accents and vowel points. Common English words such as “and” are not required outside quotes. English questions such as “What is erosion?” or “Can you explain erosion?” are searched as “erosion”, unless the question is a title in the folder. Of wordings that say the same, only the first counts. Reference lists and indexes rank below pages that discuss the subject. No semantic search. Greek and Hebrew scans are not recognized.
- **Formats.** PDFs are read by physical page. EPUB, Word (.docx, .doc), RTF, OpenDocument and plain text are cut into sections of about 3,000 characters at paragraph breaks; EPUB sections carry their chapter heading. Copy-protected EPUBs, Kindle books, Google Docs links, Pages documents, password-protected and damaged files are listed with a reason and not read. PDFs that open normally but are marked “no copying” by their publisher are read too, and the Library tab lists them. Each document is limited to 1 GiB, 5,000 pages or sections, 24 MiB of text and 60 seconds.
- **Quotes.** Checking reports an exact match, or a normalized match naming each ignored difference (typography, line-break hyphens, case, diacritics), with the verbatim text.
- **Folder.** The app rescans about every minute and on demand, except while reading is paused. Moved or identical files keep their source ID and are not read again. Hidden files, symlinks and package contents are skipped; online-only files are listed so you can download them first. Indexing pauses while less than 1 GB of disk space is free.
- **Access.** The helper opens the index read-only, never accepts a file path from ChatGPT and records only the time of successful lookups. Any enabled MCP client can read text from every indexed file. To disconnect, delete `smart_researcher` in ChatGPT, then choose **Remove…** on the Library tab; this empties the index but cannot erase ChatGPT conversations.

</details>

## Development

Use an Apple silicon Mac with Xcode command line tools, Git and Python 3.11 or newer. The build downloads only Sparkle and the disk image tool, both pinned by digest. Run these at the project root:

| Command | Purpose |
|---|---|
| `make doctor` | Check the native toolchain, SQLite FTS5 and optional desktop runtime |
| `make status` | Show release tasks, blockers and next acceptance criteria |
| `make check` | Validate workflow tests, queue, source paths, documentation links and app plist |
| `make ci` | Build and run the synthetic test suites, ZIP and disk image checks without ChatGPT |
| `make verify` | Run those checks with installed ChatGPT runtime integration |
| `make release-check` | Require verification and recorded completion of all release tasks |
| `make demo` | Generate a disposable folder of fictional PDFs for trying the app |
| `make screens`, `make site-screens` | Render the app's windows for design review and for the download page |

`make app` builds `dist/Smart Researcher.app` with a local ad hoc signature; open it from Finder and allow it once with **Open Anyway**. Choose the folder from `make demo`, never a confidential one. Tests use disposable profiles and fictional data; `make verify` talks to the installed ChatGPT runtime without starting a model turn. A green build cannot establish account compatibility, research quality or permission to distribute.

Use `./scripts/project-git` as Git in this workspace; see [Git setup](AGENTS.md#git-setup). Maintainer guides: [workflow](AGENTS.md), [design and release targets](docs/maintainers/design.md), [release tasks](harness/tasks.json), [desktop trial](docs/maintainers/desktop-trial.md), [releasing](docs/maintainers/releasing.md), [error codes](docs/maintainers/error-codes.md).

## Licence

[MIT](LICENSE). The app bundles [Sparkle](https://sparkle-project.org), whose licence ships inside the app as `Sparkle License.txt`.
