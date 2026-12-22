import AppKit

let livePilotBundleID = "local.smartresearcher.pilot"

/// Removes everything Smart Researcher created on this Mac. The researcher's own files are never touched.
enum Uninstaller {
  /// macOS and Sparkle keep writing these under the bundle ID until the app exits, so a separate
  /// process deletes them once it has quit. Arguments are passed positionally, never spliced into the script.
  private static let cleanupScript = """
    [ -n "$2" ] && [ -n "$4" ] || exit 1
    attempts=0
    while kill -0 "$1" 2>/dev/null && [ "$attempts" -lt 600 ]; do sleep 0.1; attempts=$((attempts + 1)); done
    rm -rf "$3" "$4/Library/Caches/$2" "$4/Library/HTTPStorages/$2" "$4/Library/HTTPStorages/$2.binarycookies" \
      "$4/Library/Saved Application State/$2.savedState" "$4/Library/WebKit/$2"
    for folder in "$(/usr/bin/getconf DARWIN_USER_CACHE_DIR)" "$(/usr/bin/getconf DARWIN_USER_TEMP_DIR)"; do
      [ -n "$folder" ] && rm -rf "${folder%/}/$2"
    done
    /usr/bin/defaults delete "$2" >/dev/null 2>&1
    rm -f "$4/Library/Preferences/$2.plist"
    /usr/bin/tccutil reset All "$2" >/dev/null 2>&1
    exit 0
    """

  private static var isTest: Bool { ProcessInfo.processInfo.environment["SR_TEST_HOME"] != nil }

  /// A test run may use the live bundle ID; its preferences and caches then belong to the real installation.
  static var ownsBundleLeftovers: Bool {
    guard let bundleID = Bundle.main.bundleIdentifier,
      bundleID.hasPrefix("local.smartresearcher."),
      bundleID.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" })
    else { return false }
    return !(isTest && bundleID == livePilotBundleID)
  }

  static func removeLeftoversAfterExit() {
    let storage = Storage.folder.standardizedFileURL.path
    let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    guard ownsBundleLeftovers, let bundleID = Bundle.main.bundleIdentifier,
      storage.hasPrefix(home + "/") || isTest, storage != "/", storage != home
    else { return }
    UserDefaults.standard.removePersistentDomain(forName: bundleID)
    let cleanup = Process()
    cleanup.executableURL = URL(fileURLWithPath: "/bin/sh")
    cleanup.arguments = ["-c", cleanupScript, "sh", String(getpid()), bundleID, storage, home]
    try? cleanup.run()
  }

  /// Tests never move a copy to the user's Trash. A translocated or read-only copy cannot be moved.
  static func moveAppToTrash() async -> Bool {
    guard !isTest else { return true }
    do {
      _ = try await NSWorkspace.shared.recycle([Bundle.main.bundleURL])
      return true
    } catch { return false }
  }
}

extension LibraryModel {
  /// Returns false if the app could not move itself to the Trash, so the window asks for it to be dragged there.
  func uninstall() async -> Bool? {
    guard await removeAllData() else { return nil }
    Uninstaller.removeLeftoversAfterExit()
    return await Uninstaller.moveAppToTrash()
  }
}
