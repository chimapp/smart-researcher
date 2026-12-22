import AppKit
import SwiftUI

@main
struct SmartResearcher: App {
  @StateObject private var model = LibraryModel()
  @StateObject private var windowState = WindowState()
  @StateObject private var updater = AppUpdater()
  @AppStorage("traditional") private var useChinese =
    Locale.preferredLanguages.first?.hasPrefix("zh") == true
  private var text: Localizer { Localizer(useChinese: useChinese) }

  var body: some Scene {
    Window("Smart Researcher", id: "library") {
      MainWindow(model: model, useChinese: $useChinese, state: windowState)
        .frame(minWidth: 600, minHeight: 480)
        .task { await uninstallForTestIfRequested(model) }
    }
    .defaultSize(width: 760, height: 640)
    .commands {
      CommandGroup(after: .appInfo) {
        UpdateCommand(updater: updater, text: text)
        WindowCommand(text("Uninstall Smart Researcher…", "解除安裝 Smart Researcher⋯")) {
          windowState.confirmingUninstall = true
        }.disabled(!model.canChangeFolder)
      }
      CommandGroup(before: .toolbar) { SectionCommands(state: windowState, text: text) }
      CommandMenu(text("Library", "資料庫")) {
        LibraryCommands(model: model, state: windowState, text: text)
      }
      CommandGroup(replacing: .help) {
        Button(text("Getting Started Guide", "開始使用指南")) { openGettingStartedGuide() }
      }
    }
    MenuBarExtra("Smart Researcher", systemImage: "books.vertical") {
      MenuActions(model: model, text: text)
    }
  }
}

/// Lets tests run the real uninstall, including what the app leaves while it quits.
@MainActor private func uninstallForTestIfRequested(_ model: LibraryModel) async {
  let environment = ProcessInfo.processInfo.environment
  guard environment["SR_TEST_HOME"] != nil, environment["SR_TEST_UNINSTALL"] == "1" else { return }
  try? await Task.sleep(for: .seconds(5))
  if await model.uninstall() == true { NSApp.terminate(nil) }
}

func openGettingStartedGuide() {
  guard let guide = Bundle.main.url(forResource: "Getting Started", withExtension: "pdf") else { return }
  NSWorkspace.shared.open(guide)
}

/// A menu command that brings the window forward, because its result appears there.
struct WindowCommand: View {
  let title: String
  let action: () -> Void
  @Environment(\.openWindow) private var openWindow

  init(_ title: String, action: @escaping () -> Void) {
    self.title = title
    self.action = action
  }

  var body: some View {
    Button(title) {
      openWindow(id: "library")
      NSApp.activate(ignoringOtherApps: true)
      action()
    }
  }
}

struct SectionCommands: View {
  @ObservedObject var state: WindowState
  let text: Localizer

  var body: some View {
    WindowCommand(text("Library", "資料庫")) { state.section = .library }.keyboardShortcut("1")
    WindowCommand(text("Connect ChatGPT", "連接 ChatGPT")) { state.section = .connect }.keyboardShortcut("2")
    WindowCommand(text("Check a Source", "核對出處")) { state.section = .checkSource }.keyboardShortcut("3")
    Divider()
  }
}

struct MenuActions: View {
  @ObservedObject var model: LibraryModel
  let text: Localizer
  @Environment(\.openWindow) var openWindow
  var body: some View {
    Button(text("Open Smart Researcher", "開啟 Smart Researcher")) {
      openWindow(id: "library")
      NSApp.activate(ignoringOtherApps: true)
    }
    Button(text("Check for New Files", "檢查新檔案")) { model.checkForNewFiles() }
      .disabled(!model.hasFolder || !model.canCheckForNewFiles)
    Divider()
    Button(text("Quit Smart Researcher", "結束 Smart Researcher")) { NSApp.terminate(nil) }
  }
}


/// Every window action is also here, with shortcuts for the common ones, for keyboard-only use.
struct LibraryCommands: View {
  @ObservedObject var model: LibraryModel
  @ObservedObject var state: WindowState
  let text: Localizer

  var body: some View {
    WindowCommand(model.hasFolder ? text("Change Folder…", "更換資料夾⋯") : text("Choose Folder…", "選擇資料夾⋯")) {
      state.section = .library
      state.chooseFolder(for: model, text)
    }
    .keyboardShortcut("o").disabled(!model.canChangeFolder)
    Button(text("Check for New Files", "檢查新檔案")) { model.checkForNewFiles() }
      .keyboardShortcut("r").disabled(!model.hasFolder || !model.canCheckForNewFiles)
    Button(text("Show in Finder", "在 Finder 中顯示")) { model.revealFolder() }
      .disabled(!model.hasFolder)
    Divider()
    WindowCommand(text("Copy Command to Launch", "複製 Command to launch")) {
      state.section = .connect
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(BundledHelpers.url(named: "smart-researcher").path, forType: .string)
    }
    .keyboardShortcut("c", modifiers: [.command, .shift])
    WindowCommand(text("Test Connection", "測試連接")) {
      state.section = .connect
      model.testConnector()
    }
    .keyboardShortcut("t", modifiers: [.command, .shift])
    Divider()
    WindowCommand(text("Read All Files Again…", "重新讀取所有檔案⋯")) { model.requestFullReread() }
      .disabled(!model.hasFolder || model.isBusy)
    WindowCommand(text("Remove Folder…", "移除資料夾⋯")) { state.confirmingRemoval = true }
      .disabled(!model.hasFolder || !model.canChangeFolder)
  }
}
