PROBE := .build/smart-researcher-probe

.DEFAULT_GOAL := app
export PYTHONOPTIMIZE := 0

.PHONY: probe test desktop-test
probe: $(PROBE)
	@printf 'STDIO command: %s/%s\n' "$(CURDIR)" "$(PROBE)"

$(PROBE): tests/compat/MacProbe/main.swift Makefile
	mkdir -p .build
	xcrun swiftc -module-cache-path .build/module-cache -O $< -o $@

test: probe
	python3 tests/probe.py

desktop-test: test
	python3 tests/desktop.py

FLAGS := -O -target arm64-apple-macos14.0 -module-cache-path .build/module-cache

# Sparkle is the only third-party code in the app. Update the version and digest together.
SPARKLE_VERSION := 2.10.1
SPARKLE_SHA256 := 1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
SPARKLE := .build/sparkle/$(SPARKLE_VERSION)
include packaging/updates.mk

$(SPARKLE)/Sparkle.framework:
	mkdir -p "$(SPARKLE)"
	curl --fail --location --silent --show-error -o "$(SPARKLE).tar.xz" \
	  "https://github.com/sparkle-project/Sparkle/releases/download/$(SPARKLE_VERSION)/Sparkle-$(SPARKLE_VERSION).tar.xz"
	echo "$(SPARKLE_SHA256)  $(SPARKLE).tar.xz" | shasum -a 256 -c -
	tar -xJf "$(SPARKLE).tar.xz" -C "$(SPARKLE)"
	test -d "$@"
LIB := $(wildcard Sources/Library/*.swift)
CONTENTS := dist/Smart Researcher.app/Contents

.build/bin:
	mkdir -p $@

.build/bin/ui: $(LIB) $(wildcard Sources/Desktop/*.swift) Makefile $(SPARKLE)/Sparkle.framework | .build/bin
	xcrun swiftc $(FLAGS) -parse-as-library -F $(SPARKLE) -framework Sparkle \
	  -Xlinker -rpath -Xlinker @executable_path/../Frameworks $(LIB) Sources/Desktop/*.swift -o $@

VIEWS := $(filter-out Sources/Desktop/SmartResearcher.swift Sources/Desktop/Updates.swift,$(wildcard Sources/Desktop/*.swift))

.build/bin/screens: $(LIB) $(VIEWS) tests/Screens/main.swift Makefile | .build/bin
	xcrun swiftc $(FLAGS) $(LIB) $(VIEWS) tests/Screens/main.swift -o $@

# Renders window states to .build/screens for design review without screen capture.
screens: .build/bin/screens
	rm -rf .build/screens-profile && rm -rf .build/screens && SR_TEST_HOME="$(CURDIR)/.build/screens-profile" .build/bin/screens .build/screens

# Download page screenshots. Run from a stand-in app bundle so they show the installed helper path.
SITE_SCREENS_APP := .build/site-screens/Applications/Smart Researcher.app
site-screens: .build/bin/screens
	rm -rf .build/site-screens site/screens && mkdir -p "$(SITE_SCREENS_APP)/Contents/MacOS"
	cp .build/bin/screens "$(SITE_SCREENS_APP)/Contents/MacOS/screens"
	SR_TEST_HOME="$(CURDIR)/.build/site-screens/profile" "$(SITE_SCREENS_APP)/Contents/MacOS/screens" site/screens --site

.build/bin/mcp: $(LIB) $(wildcard Sources/MCP/*.swift) Makefile | .build/bin
	xcrun swiftc $(FLAGS) Sources/Library/Errors.swift Sources/Library/Store.swift Sources/Library/LetterPairs.swift Sources/Library/RunningHeads.swift Sources/Library/ReferenceLists.swift Sources/Library/PublicationDetails.swift Sources/Library/Retrieval.swift Sources/Library/SearchQuery.swift Sources/Library/Questions.swift Sources/Library/BookSearch.swift Sources/Library/PageBreaks.swift Sources/Library/Excerpts.swift Sources/Library/QuoteMatching.swift Sources/Library/SearchFolding.swift Sources/Library/SubjectPacks.swift Sources/Library/ChapterAndVerse.swift Sources/Library/BiblePack.swift Sources/Library/IdentifierPack.swift Sources/MCP/*.swift -o $@

.build/bin/reader: Sources/Library/Store.swift Sources/Library/LetterPairs.swift Sources/Library/RunningHeads.swift Sources/Library/ReferenceLists.swift Sources/Library/PublicationDetails.swift Sources/Library/SearchFolding.swift Sources/Worker/main.swift Makefile | .build/bin
	xcrun swiftc $(FLAGS) Sources/Library/Errors.swift Sources/Library/Store.swift Sources/Library/LetterPairs.swift Sources/Library/RunningHeads.swift Sources/Library/ReferenceLists.swift Sources/Library/PublicationDetails.swift Sources/Library/SearchFolding.swift Sources/Worker/main.swift -o $@

.build/bin/driver: $(LIB) tests/Mac/main.swift Makefile | .build/bin
	xcrun swiftc $(FLAGS) $(LIB) tests/Mac/main.swift -o $@

.build/AppIcon.icns: packaging/icon.swift
	mkdir -p .build/AppIcon.iconset
	xcrun swift -module-cache-path .build/module-cache $<

.PHONY: app app-test verify zip dmg screens site-screens release
app: .build/bin/ui .build/bin/mcp .build/bin/reader .build/AppIcon.icns packaging/Info.plist packaging/updates.mk
	rm -rf "$(CONTENTS)/Resources"
	mkdir -p "$(CONTENTS)/MacOS" "$(CONTENTS)/Helpers" "$(CONTENTS)/Resources"
	cp packaging/Info.plist "$(CONTENTS)/Info.plist"
	if [ -n "$(UPDATE_PUBLIC_KEY)" ]; then \
	  plutil -insert SUPublicEDKey -string "$(UPDATE_PUBLIC_KEY)" "$(CONTENTS)/Info.plist" && \
	  plutil -insert SUEnableAutomaticChecks -bool YES "$(CONTENTS)/Info.plist" && \
	  plutil -insert SUAutomaticallyUpdate -bool YES "$(CONTENTS)/Info.plist"; fi
	if [ -n "$(UPDATE_FEED_URL)" ]; then plutil -insert SUFeedURL -string "$(UPDATE_FEED_URL)" "$(CONTENTS)/Info.plist"; fi
	rm -rf "$(CONTENTS)/Frameworks" && mkdir -p "$(CONTENTS)/Frameworks"
	ditto "$(SPARKLE)/Sparkle.framework" "$(CONTENTS)/Frameworks/Sparkle.framework"
	cd "$(CONTENTS)/Frameworks/Sparkle.framework" && \
	  rm -rf XPCServices Headers PrivateHeaders Modules \
	    Versions/B/XPCServices Versions/B/Headers Versions/B/PrivateHeaders Versions/B/Modules
	codesign --force --sign - "$(CONTENTS)/Frameworks/Sparkle.framework/Versions/B/Updater.app"
	codesign --force --sign - "$(CONTENTS)/Frameworks/Sparkle.framework/Versions/B/Autoupdate"
	codesign --force --sign - "$(CONTENTS)/Frameworks/Sparkle.framework"
	cp .build/AppIcon.icns "$(CONTENTS)/Resources/"
	cp docs/mac-quick-start.pdf "$(CONTENTS)/Resources/Getting Started.pdf"
	cp "$(SPARKLE)/LICENSE" "$(CONTENTS)/Resources/Sparkle License.txt"
	cp .build/bin/ui "$(CONTENTS)/MacOS/SmartResearcher"
	cp .build/bin/mcp "$(CONTENTS)/Helpers/smart-researcher"
	cp .build/bin/reader "$(CONTENTS)/Helpers/PDFReader"
	codesign --force --sign - --identifier local.smartresearcher.mcp "$(CONTENTS)/Helpers/smart-researcher"
	codesign --force --sign - --identifier local.smartresearcher.reader "$(CONTENTS)/Helpers/PDFReader"
	codesign --force --sign - "dist/Smart Researcher.app"
	codesign --verify --strict --deep "dist/Smart Researcher.app"

app-test: app .build/bin/driver .build/bin/model-test
	python3 tests/library.py
	python3 tests/hardening.py
	python3 tests/formats.py
	python3 tests/scanned.py
	python3 tests/search_quality.py && python3 tests/benchmark.py
	python3 tests/ranking.py
	python3 tests/book_search.py
	python3 tests/reading.py
	python3 tests/printed_text.py
	python3 tests/book_details.py
	python3 tests/search_speed.py

verify: doctor check desktop-test package-test .build/bin/driver .build/bin/model-test
	python3 tests/library.py --desktop
	python3 tests/updates.py
	python3 tests/uninstall.py

# Bumps the version, runs CI (which builds the disk image), then zips, signs and writes the feed.
# Uploads nothing: see the release runbook.
release:
	@test -n "$(VERSION)" || { echo "Usage: make release VERSION=1.2.3"; exit 1; }
	@test -z "$$(./scripts/project-git status --porcelain)" || { echo "Commit or stash changes first"; exit 1; }
	python3 scripts/release.py bump "$(VERSION)"
	$(MAKE) ci
	python3 scripts/release.py package --app "dist/Smart Researcher.app" --output dist/release \
	  --download-url "https://github.com/$(UPDATE_REPOSITORY)/releases/download/v$(VERSION)/Smart-Researcher.zip" \
	  --feed site/appcast.xml --key-account "$(UPDATE_KEY_ACCOUNT)"
	cp dist/Smart-Researcher.dmg dist/release/Smart-Researcher.dmg

zip: app
	ditto -c -k --keepParent "dist/Smart Researcher.app" dist/Smart-Researcher-Mac-pilot.zip

# The download is a disk image whose window shows the app, an arrow and Applications. Updates still use the ZIP.
DMG_TOOLS := .build/dmgbuild
$(DMG_TOOLS)/bin/dmgbuild: packaging/dmg/requirements.txt
	@python3 -c 'import sys; sys.exit(sys.version_info < (3, 11))' || { echo "The disk image needs Python 3.11 or newer"; exit 1; }
	rm -rf $(DMG_TOOLS) && python3 -m venv $(DMG_TOOLS)
	$(DMG_TOOLS)/bin/pip install --quiet --disable-pip-version-check --require-hashes --no-deps --only-binary :all: \
	  -r packaging/dmg/requirements.txt

dmg: app $(DMG_TOOLS)/bin/dmgbuild packaging/dmg/settings.py packaging/dmg/background.tiff
	rm -f dist/Smart-Researcher.dmg
	$(DMG_TOOLS)/bin/dmgbuild -s packaging/dmg/settings.py -D app="dist/Smart Researcher.app" "Smart Researcher" dist/Smart-Researcher.dmg

.build/bin/model-test: $(LIB) Sources/Desktop/LibraryModel.swift Sources/Desktop/SourceSearch.swift tests/AppModel/Trial.swift Makefile | .build/bin
	xcrun swiftc $(FLAGS) -parse-as-library $(LIB) Sources/Desktop/LibraryModel.swift Sources/Desktop/SourceSearch.swift tests/AppModel/Trial.swift -o $@

.PHONY: doctor status check ci package-test release-check git-link demo
doctor:
	@sw_vers -productVersion
	@test "$$(uname -m)" = arm64 || { echo "Use a native Apple silicon Mac"; exit 1; }
	@xcrun swiftc -version
	@python3 --version
	@git --version
	@/usr/bin/sqlite3 :memory: 'CREATE VIRTUAL TABLE trial USING fts5(text); SELECT sqlite_version();'
	@python3 -c 'import sys; sys.path.insert(0, "tests"); import desktop; print("ChatGPT runtime available" if desktop.CLI.is_file() else "ChatGPT runtime missing. Only make verify and desktop-test require it.")'

status:
	@python3 scripts/harness.py status

check:
	@python3 -m unittest discover -s tests -p 'test_*.py'
	@python3 scripts/harness.py check
	@plutil -lint packaging/Info.plist

package-test: zip dmg
	@python3 tests/package.py
	@python3 tests/disk_image.py

ci: doctor check test app-test package-test

release-check: verify
	@python3 scripts/harness.py release

git-link:
	@python3 scripts/git_link.py

demo: .build/bin/driver .build/bin/reader
	@dir=$$(mktemp -d "$(CURDIR)/.build/demo.XXXXXX") && \
	export SR_TEST_HOME="$$dir/profile" SR_TEST_READER="$(CURDIR)/.build/bin/reader" && \
	.build/bin/driver fixtures "$$dir/Fictional Library" && \
	.build/bin/driver add "$$dir/Extra" && \
	printf 'Choose this synthetic folder in the app\n%s\n' "$$dir/Fictional Library"
