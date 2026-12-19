# Releasing an update

Installed copies check the feed at `https://chimapp.github.io/smart-researcher/appcast.xml` and install a signed update when the app quits. The download page and feed live in `site/` and are published by the Pages workflow. Each release has two GitHub Release assets: the disk image people download, and the ZIP that updates use.

## Once

- **Signing key.** The private EdDSA key is in the release Mac's login Keychain under the account `smart-researcher`. Its public half is `UPDATE_PUBLIC_KEY` in `packaging/updates.mk`. Back it up once to a password manager: run `.build/sparkle/*/bin/generate_keys --account smart-researcher -x key.txt`, store the contents, then delete `key.txt`. Without this key, installed copies can never be updated. Never commit it or paste it into chat.
- **Pages.** After the repository is public, set **Settings → Pages → Source** to **GitHub Actions**.

## Each release

1. On the release Mac, run `make verify` and the [desktop trial](desktop-trial.md) steps the change affects.
2. Run `make release VERSION=1.2.3`. It refuses uncommitted changes, raises the build number in `packaging/Info.plist`, runs `make ci`, checks that the app's public key matches the Keychain key, then writes `dist/release/Smart-Researcher.dmg`, `dist/release/Smart-Researcher.zip` and `site/appcast.xml`. Nothing is uploaded.
3. Review and commit `packaging/Info.plist` and `site/appcast.xml`.
4. With the owner's approval for this release, upload the disk image and ZIP first, then the feed, so the feed never points at a missing file:
   `gh release create v1.2.3 dist/release/Smart-Researcher.dmg dist/release/Smart-Researcher.zip --title "Smart Researcher 1.2.3" --notes "…"`, then push `main`.
5. Confirm the download button fetches the new disk image and its window shows the app, the arrow and Applications, and that an older installed copy shows the new version after it quits once.

## Guide and screenshots

When the app's wording or screens change, refresh what the download page shows:

- **Guide.** Edit `docs/mac-quick-start.html`, then print it to `docs/mac-quick-start.pdf` with headless Chrome: `"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --no-pdf-header-footer --print-to-pdf="$PWD/docs/mac-quick-start.pdf" "file://$PWD/docs/mac-quick-start.html"`. The app bundles the PDF and the Pages workflow publishes it as `getting-started.pdf`.
- **Screenshots.** Run `make site-screens`. It renders the Library, Connect ChatGPT and Check a Source tabs in both languages to `site/screens` from fictional data.

## If a release is bad

Do not reuse a version. Fix the problem and release a higher version; copies that already updated move on to it. To stop the bad version spreading first, revert `site/appcast.xml` to the previous release and push.
