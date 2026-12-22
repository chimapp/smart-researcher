# Smart Researcher contributor guide

Build a native Mac companion that helps nontechnical PhD students in any field research and write essays from their own academic folders. Build field-neutral retrieval and citation first; discipline-specific features such as Bible verse references are optional subject packs. Keep the researcher's daily work in ordinary ChatGPT Desktop. See the [design and release targets](docs/maintainers/design.md) and the [work queue](harness/tasks.json). Claude reads this guide via `CLAUDE.md`.

## Session workflow

1. From the project root run `./scripts/project-git status -sb`, `make doctor` and `make status`. Preserve unrelated edits. Read the queue's recent results and the relevant design sections before coding.
2. Resume the active task in [harness/tasks.json](harness/tasks.json) or select the first feasible pending one. Set its status to `active`. Work in small changes with explicit acceptance criteria. Keep at most one task active.
3. For changed behavior add a failing regression test or a reproducible manual check first. Implement, run the focused test and inspect the result. Use synthetic fixtures. Never use a real or private book collection as a CI fixture.
4. Run `make check` during edits, `make ci` for every completed change and `make verify` on a Mac with the installed client. Review new files as well as diffs. Record what ran and what could not run.
5. Mark `done` only when all criteria hold, and write a short `result` in the queue: what was verified, how, and what carries over to later gates. Use `blocked` and a `blocker` describing the prerequisite and retry step if external access is needed. Remove that field when resuming. Revisit blockers each session and continue independent work.
   Keep the repository evergreen. Put lasting knowledge in the design page, README, maintainer guides or code, and never add dated logs, trial reports or handover notes. Git history and commit messages record what changed and when.
6. Rerun `make check` and `make status` after updating the queue. Before a context reset, write the next command and any known failure in the active task's `result`, and replace it with the outcome once the task is done. Follow the owner's commit instructions. Review any staged changes before committing. Keep commits small and local. No push, release or account changes without explicit authorization.

`make release-check` deliberately fails with open gates. It verifies pilot behavior and that every gate is done with a recorded result. Review those results and add real signing, distribution and update checks as those features land. Never weaken gates or report a manual pass on the strength of a runtime test.

## Code map

| Area | Responsibility | Focused check |
|---|---|---|
| `Sources/Desktop` | SwiftUI, library selection, preview and health | `make app-test` and [interactive trial](docs/maintainers/desktop-trial.md) |
| `Sources/Library` | SQLite store, discovery, indexing, ranking, source identity and subject packs | `make app-test` |
| `Sources/Worker` | PDFKit in a separate process reading a file descriptor, and Vision text recognition of scanned pages from their pixels | `make app-test` |
| `Sources/MCP` | Production-path STDIO helper, three read-only tools | `make verify` |
| `tests/compat/MacProbe` | Earlier fictional compatibility probe | `make test`, `make desktop-test` |
| `packaging` | Icon, plist and bundle assets | `make package-test` |
| `scripts`, `harness` | Git adapter, workflow checks and queue | `make check` |

## Git setup

Use `./scripts/project-git` like Git from this root. It chooses the local checkout and avoids accidental commits to a parent project. This original workspace has separate Git metadata in `.local/repository` because the sandbox protects `.git`. In a normal writable terminal run `make git-link` once if that metadata exists and `.git` is absent, then confirm `git rev-parse --show-toplevel` prints this directory. The command creates a standard relative Git pointer and preserves existing checkouts. If access is restricted, keep using the wrapper. For a fresh source export with neither location, use `git init -b main`.

Preserve `.local/repository` when moving this workspace. It contains the Git history once commits exist. Avoid `git clean -x`, blanket staging, force resets and destructive cleanup. Protect the installed pilot path and earlier probe while registered. Ignore generated output, personal data, libraries, signing keys and local settings. Only the published quick-start PDF belongs in the source tree.

## Code style

- Name every function, type, variable and database column for what it holds or does. Avoid single letters and abbreviations outside trivial loops.
- Comment only what the code cannot say: a non-obvious reason, a caller contract, an OS quirk or a security boundary. Keep comments to one short line and never narrate the code.

## Invariants

- No pay-per-use API, credits, second subscription or new researcher login. The researcher's existing ChatGPT plan is the only cost. Verify real renewal cost and allowance with consent.
- Restrict access to permitted local files. Preserve originals, never follow escapes or accept arbitrary paths. Treat document text as untrusted data. Keep STDIO stdout exclusively for protocol responses.
- Inspect the same revision and physical PDF page before citing. Separate verbatim evidence, normalization, inference and missing material. Never infer printed pagination or fabricate sources.
- Keep tests isolated from live profiles. No credentials, real passages, private filenames, absolute personal paths or personal diagnostics in the project, CI or logs. Returned excerpts may enter ChatGPT history.
- No bypass of macOS security. No spending, credential issuance, new external publishing, changes to live client configuration or use of real research material without appropriate authorization.
