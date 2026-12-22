# Error codes

Every error the app or the ChatGPT helper reports carries a stable code. The window shows a plain message, a next step and the code. **Copy Details** copies the version, code, time, macOS version, the English message and the technical detail, with the home folder shortened to `~`. ChatGPT sees the English message followed by the code, for example `… (SR-401)`.

The window logs each error to the unified log. The code and message are public; the detail is private. To read it on the researcher's Mac (with permission), run `log show --last 1h --predicate 'subsystem == "local.smartresearcher.pilot"' --info`. Private detail appears as `<private>` unless the Mac has a logging profile installed. In that case ask for **Copy Details** instead.

Codes are defined in `Sources/Library/Errors.swift`. Plain wording lives in `Sources/Desktop/ProblemBanner.swift`. Add a case to both, and a row here, for every new failure. Never reuse a retired code.

| Code | Meaning | Typical cause | What to check |
|---|---|---|---|
| SR-101 | Data folder cannot be protected | `chmod` on Application Support/Smart Researcher failed | Ownership and permissions of the profile folder |
| SR-102 | Index cannot be opened | No index yet, or the helper ran before the app set one up | Whether the app has been opened and a folder chosen |
| SR-103 | Index read or write failed | SQLite error or damaged file; detail holds the SQLite message | Disk health, free space; Library › Read All Files Again |
| SR-104 | Index busy | Another process held the index lock for over 2 s (a check) or 10 s (other work) | A long scan, or a stuck second copy of the app |
| SR-105 | Update unfinished | Helper found an older schema the app has not migrated | Open the app once |
| SR-106 | Data cannot be removed | Uninstall could not delete the profile folder | Permissions of Application Support/Smart Researcher |
| SR-201 | No folder chosen | Helper or window used before setup | Library tab |
| SR-202 | Folder unavailable or replaced | Moved, renamed, or its external disk not connected; also when choosing a folder that has just gone | Folder identity in settings.json against the disk |
| SR-203 | Folder not allowed | Root, the home folder, or the app's own data folder | Ask for a dedicated folder to be chosen |
| SR-301 | Disk almost full | Less than 1 GB free; reading pauses | Free space |
| SR-401 | Source changed | Cited file edited, moved or deleted since it was read | Check for New Files, then search again |
| SR-402 | Invalid source ID | Not a 16-character hexadecimal ID | What ChatGPT returned |
| SR-403 | Page unavailable | Page out of range or without text | The PDF page count; scanned pages |
| SR-404 | File cannot be opened | PDFKit or the default app for its format refused the file | Open the file by hand in Finder |
| SR-501 | Invalid search | Empty query or more than twenty keywords | The query text |
| SR-502 | Unknown reference | The reference filter is not one whole reference of a switched-on subject pack | The pack's aliases in `Sources/Library/*Pack.swift` |
| SR-503 | Reference search off | The reference belongs to a subject pack that is switched off | **Library › Advanced options** |
| SR-601 | Invalid tool request | ChatGPT sent an unknown tool or malformed fields | Helper request in ChatGPT's MCP log |
| SR-701 | Connector not responding | Test Connection could not start the bundled helper or got no tool list in 10 s | Helper exists and is signed in `Contents/Helpers`; run it by hand with an `initialize` request |
| SR-900 | Unexpected | Any error that is not one of the above: a bug | The detail from Copy Details; add a specific code |
