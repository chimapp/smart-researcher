import Sparkle
import SwiftUI

/// Sparkle checks each update against our EdDSA public key. There is no Apple Developer ID signature.
@MainActor final class AppUpdater: ObservableObject {
  private let controller: SPUStandardUpdaterController?
  private let feed = UpdateFeed()
  @Published var canCheckForUpdates = false

  init() {
    let environment = ProcessInfo.processInfo.environment
    // A test profile never updates from the real feed: it would replace the build under test.
    let isTestWithoutFeed = environment["SR_TEST_HOME"] != nil && environment["SR_TEST_UPDATE_FEED"] == nil
    guard Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil, !isTestWithoutFeed else {
      controller = nil
      return
    }
    controller = SPUStandardUpdaterController(
      startingUpdater: true, updaterDelegate: feed, userDriverDelegate: nil)
    controller?.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheckForUpdates)
  }

  var isConfigured: Bool { controller != nil }

  func checkForUpdates() { controller?.checkForUpdates(nil) }
}

/// Tests use a local feed; the shipped app uses SUFeedURL. Updates install when the app quits.
private final class UpdateFeed: NSObject, SPUUpdaterDelegate {
  private var testEnvironment: [String: String]? {
    let environment = ProcessInfo.processInfo.environment
    return environment["SR_TEST_HOME"] == nil ? nil : environment
  }

  func feedURLString(for updater: SPUUpdater) -> String? {
    testEnvironment?["SR_TEST_UPDATE_FEED"]
  }

  /// A relaunch would drop the test environment and open the live profile.
  func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
    testEnvironment == nil
  }
}

struct UpdateCommand: View {
  @ObservedObject var updater: AppUpdater
  let text: Localizer

  var body: some View {
    if updater.isConfigured {
      Button(text("Check for Updates…", "檢查更新⋯")) { updater.checkForUpdates() }
        .disabled(!updater.canCheckForUpdates)
    }
  }
}
