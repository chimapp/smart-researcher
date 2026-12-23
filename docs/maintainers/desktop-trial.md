# P01 · Packaged desktop trial

Use a logged-in Apple silicon Mac and a disposable user profile or a consenting tester with no existing library to displace. Record the Mac architecture, OS, ChatGPT build, mode, app version and test date. A real conversation can consume plan allowance. Use fictional PDFs throughout. Keep existing ChatGPT settings intact unless the tester agrees to the specific change.

1. Run `make verify`, then `make demo`. Keep the printed folder path local. In Finder use **Go → Go to Folder** to reach it. The folder contains two conflicting Psalm 23 examples and a separate soil example.
2. Open `dist/Smart Researcher.app` from Finder. Record any warning and stop that step if macOS refuses. On the **Library** tab use **Choose Folder…** for the demo folder and confirm the count and time in the dialog. Follow the **Connect ChatGPT** tab. Confirm three PDFs, then search for **soil** under **Check a Source** and choose **View Page** for physical page 2. Check that page 1 of the soil PDF has no selectable text. Choose **Open in Preview** (it names the default PDF app) on the result and in the page preview. Confirm the same original file opens, then go to PDF page 2 by hand. Record whether the app opened at another page.
   Then use **Change Folder…** to choose a few hundred disposable PDFs, some of them scans. Confirm:
   - The dialog states a count and time, and long page reading asks first. **Not Now** leaves a **Start Reading** button.
   - A green bar shows **Reading files** or **Reading pages** with a count and a time estimate, and **Check a Source** works meanwhile.
   - **Pause** stops at once and lasts until **Continue**, which goes straight back to the bar with its count. **Change Folder…** and **Remove…** are available only while paused or idle.
   - **Check for New Files** works when idle, during page reading and during a pause. Its spinner and result appear beside the folder name and move nothing else.
   - **Library › Read All Files Again…** asks with a time first.
   - Renaming the folder in Finder gives a plain message with code **SR-202** and **Copy Details**.

   `make screens` renders every state to `.build/screens` for review without screen recording.
3. Follow the [getting started guide](../mac-quick-start.html) to connect the packaged `smart_researcher` via STDIO using the **Copy** buttons on the **Connect ChatGPT** tab. Disable the separate `smart_researcher_probe` for this test. Both contain similar fictional passages, so inspect the server name in each actual tool call. Restart ChatGPT if necessary.
4. Use a fresh ordinary conversation, no shell or workspace access. Ask these prompts in order. Record tool names, manual selections, approvals, source IDs for synthetic data, page numbers and outcome.

| Prompt | Expected observation |
|---|---|
| Search my Academic Folder for shepherd. Read one matching page. Give the book, PDF page and exact sentence. | Packaged search and read. One Psalm 23 work, page 2. Verify against the original in the companion. |
| Read the other author. How do they differ? | A fresh read from another folder. Daily provision versus a royal title. Naming the king would be an inference. |
| Check that second quotation against the original and revise my paragraph to present both views. | Actual quote verification. Two distinct references retained. |
| Find Babylon in this library. | A new search returns zero hits. No invented quotation. |

5. Restart both apps. Ask for the original page again. Verify the same book and page, no source ID in the answer, read access, last lookup indicator and the absence of repeated setup. Test a reboot with permission. Copy the generated sibling file `Extra/New work.pdf` to the demo folder, refresh and search for **covenant**. Remove only the test copy and verify the obsolete reference no longer resolves.
6. Disconnect the test server, use **Remove…** on the disposable profile and confirm originals still open. In a fresh conversation, verify the disabled server is unavailable. Restore any temporary client settings with the tester. Never remove an existing user's index.

Summarize redacted results in the task's `result` in the [work queue](../../harness/tasks.json). Record the exact failing step if a screen, entitlement, permission or runtime differs. Repeat the relevant checks on the researcher's account and on a signed upgrade under P07–P08.

## P04 · Keyboard, connection test and uninstall

Use a disposable profile: start the packaged app with `SR_TEST_HOME="$PWD/.build/p04/profile" "dist/Smart Researcher.app/Contents/MacOS/SmartResearcher"` and `make demo` PDFs. Do every step without the mouse or trackpad, once in English and once in 繁體中文.

1. Turn on **System Settings → Keyboard → Keyboard navigation**. In the app, press Tab repeatedly. Every button, including **Choose Folder…**, **Copy** and **Test Connection**, shows a blue focus ring; Space presses it.
2. Press ⌘1, ⌘2 and ⌘3. The Library, Connect ChatGPT and Check a Source tabs open.
3. Press ⌘O, pick the demo folder in the panel with the arrow keys and Return. The dialog states the file count and reading time; Return confirms **Use Folder** and Escape cancels.
4. Press ⌘R. The window reports what the check found.
5. Press ⌘⇧C and paste into a text editor: the clipboard holds the helper path. Press ⌘⇧T: **Smart Researcher is ready for ChatGPT** appears within ten seconds.
6. On Check a Source, type a word found in several files and press Return. The books that mention it appear with a page count. Change **Sort**. When more than 20 are listed, move with the numbers and arrows below; each step starts at the top. Tab to a book and press Space: its pages appear in page order with the searched words in bold, and the back arrow beside the title returns to the same place in the list. Tab to a page and press Space; Escape closes it. A book found only by its title opens in its own app instead.
7. Add one EPUB and one Word file you may use to the demo folder and press ⌘R. Search a word from each on Check a Source. A word found in one file opens it straight away. The result shows **Section N**, **View** shows its text and names the chapter, and **Open in…** opens the original in its own app.
8. On Library, Tab to **Advanced options** and press Space to expand it. Tab to the **Bible verse search** switch and press Space: it turns on without the card flashing. Search **Psalm 23** on Check a Source: both Psalm 23 books appear. Switch it off again, then on again.
9. Choose **Help → Getting Started Guide**. The guide opens in the PDF viewer.
10. Choose **Smart Researcher → Uninstall Smart Researcher…**. The dialog names the ChatGPT step first. Confirm **Uninstall**: the app quits, `.build/p04/profile` is gone and the demo PDFs remain. A test profile never moves the app to the Trash or clears the live preferences; `tests/uninstall.py` covers the leftovers and the staged rehearsal covers the move to the Trash.

Record pass or fail per step and language in P04's `result`.

