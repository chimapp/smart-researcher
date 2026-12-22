import SwiftUI

struct LibraryScreen: View {
  @ObservedObject var model: LibraryModel
  let text: Localizer
  let chooseFolder: () -> Void
  let removeFolder: () -> Void
  @Binding var showsAdvancedOptions: Bool

  var body: some View {
    if let activity = model.activity {
      activityCard(activity)
    } else if model.hasFolder {
      folderCard
      advancedOptions
    } else {
      chooseFolderCard
    }
  }

  private func activityCard(_ activity: BackgroundActivity) -> some View {
    Card {
      HStack(spacing: 12) {
        ProgressView().controlSize(.small)
        Text(activityTitle(activity)).font(.headline)
      }
      if activity == .repairingIndex || activity == .forgettingLibrary {
        Text(text("Your files are not changed.", "你的檔案不會被改動。")).foregroundStyle(.secondary)
      }
    }
  }

  private func activityTitle(_ activity: BackgroundActivity) -> String {
    switch activity {
    case .checkingIndex: text("Getting ready…", "準備中⋯")
    case .preparingFolder: text("Setting up your folder…", "正在設定資料夾⋯")
    case .forgettingLibrary: text("Removing the folder…", "正在移除資料夾⋯")
    case .repairingIndex: text("Starting over…", "正在重新開始⋯")
    }
  }

  private var chooseFolderCard: some View {
    Card {
      VStack(spacing: 14) {
        Image(systemName: "folder.badge.plus").font(.system(size: 38)).foregroundStyle(Palette.accent)
        Text(text("Choose your academic folder", "選擇你的學術資料夾")).font(.title2.weight(.semibold))
        Text(
          text(
            "Pick the folder with your books and articles. ChatGPT can then search them.",
            "選擇存放書籍和文章的資料夾，ChatGPT 就能搜尋它們。")
        ).foregroundStyle(.secondary).multilineTextAlignment(.center)
        Button(text("Choose Folder…", "選擇資料夾⋯"), action: chooseFolder).buttonStyle(PrimaryButtonStyle())
          .padding(.top, 4)
      }
      .frame(maxWidth: .infinity).padding(.vertical, 18)
    }
  }

  private var folderName: String { URL(fileURLWithPath: model.folderPath).lastPathComponent }

  private var folderCard: some View {
    Card {
      HStack(spacing: 10) {
        Image(systemName: "folder.fill").font(.title3).foregroundStyle(Palette.accent)
        Text(folderName).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
        Spacer()
      }
      folderStatus
      if let outcome = model.checkOutcome, !model.isScanning || model.progress.isRecognizing {
        Label(outcomePhrase(outcome, isUpToDate: !model.isPaused && !model.isScanning, text), systemImage: "checkmark")
          .font(.callout).foregroundStyle(Palette.accent)
      }
      if model.hasFilesNotDownloaded && !model.isScanning { notDownloadedNotice }
      if !model.fileWarnings.isEmpty { problemList }
      if model.copyRestrictedFileCount > 0 && !model.readsCopyRestricted { copyRestrictedNotice }
      Divider().padding(.vertical, 2)
      HStack(spacing: 10) {
        Button(text("Check for New Files", "檢查新檔案")) { model.checkForNewFiles() }
          .disabled(!model.canCheckForNewFiles)
          .help(text("New files are also added by themselves every minute.", "程式每分鐘也會自動加入新檔案。"))
        Button(text("Show in Finder", "在 Finder 中顯示")) { model.revealFolder() }
        Button(text("Change Folder…", "更換資料夾⋯"), action: chooseFolder)
          .disabled(!model.canChangeFolder).help(model.canChangeFolder ? "" : pauseFirst)
        Spacer()
        Button(text("Remove…", "移除⋯"), action: removeFolder)
          .buttonStyle(TextButtonStyle(color: .red))
          .disabled(!model.canChangeFolder)
          .help(
            model.canChangeFolder
              ? text("Stop using this folder. Your files are not deleted.", "停止使用此資料夾，檔案不會被刪除。") : pauseFirst)
      }
      .buttonStyle(SecondaryButtonStyle())
    }
  }

  private var pauseFirst: String {
    text("Pause the reading first, or wait until it finishes.", "請先暫停讀取，或等候讀取完成。")
  }

  @ViewBuilder private var folderStatus: some View {
    let progress = model.progress
    if model.isScanning && progress.isRecognizing && progress.pagesToRecognize > 0 {
      ProgressBar(fraction: Double(progress.pagesRecognized) / Double(progress.pagesToRecognize))
      HStack {
        Text(
          text(
            "Reading pages · \(progress.pagesRecognized) of \(progress.pagesToRecognize)",
            "正在讀取頁面 · \(progress.pagesRecognized) / \(progress.pagesToRecognize)"))
        if let seconds = model.secondsRemaining {
          Text("· " + text("\(durationPhrase(seconds, text)) left", "剩\(durationPhrase(seconds, text))"))
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button(text("Pause", "暫停")) { model.pauseScan() }.buttonStyle(TextButtonStyle())
          .help(text("Pause if your Mac feels slow. Click Continue when you are ready.",
                     "Mac 變慢時可以暫停，準備好再按「繼續」。"))
      }
    } else if model.isScanning && !progress.isFindingFiles && progress.needsReading > 0 {
      ProgressBar(fraction: Double(model.filesRead) / Double(model.filesToRead))
      HStack {
        Text(
          text(
            "Reading files · \(model.filesRead) of \(model.filesToRead)",
            "正在讀取檔案 · \(model.filesRead) / \(model.filesToRead)"))
        if let seconds = model.secondsRemaining {
          Text("· " + text("\(durationPhrase(seconds, text)) left", "剩\(durationPhrase(seconds, text))"))
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button(text("Pause", "暫停")) { model.pauseScan() }.buttonStyle(TextButtonStyle())
          .help(text("Pause if your Mac feels slow. Click Continue when you are ready.",
                     "Mac 變慢時可以暫停，準備好再按「繼續」。"))
      }
    } else if model.isScanning && model.showsCheckProgress {
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text(text("Checking for new files…", "正在檢查新檔案⋯")).foregroundStyle(.secondary)
      }
    } else if model.isPaused {
      HStack {
        Image(systemName: "pause.circle.fill").foregroundStyle(.secondary)
        Text(text("Reading paused", "已暫停讀取"))
        Spacer()
        Button(text("Continue", "繼續")) { model.continueReading() }.buttonStyle(PrimaryButtonStyle())
      }
    } else if let waiting = model.pendingReading {
      HStack {
        Image(systemName: "clock").foregroundStyle(.secondary)
        Text(
          text(
            "\(readingAmount(waiting, text)) not read yet · takes \(durationPhrase(waiting.seconds, text))",
            "\(readingAmount(waiting, text)) 尚未讀取 · 需時\(durationPhrase(waiting.seconds, text))"))
        Spacer()
        Button(text("Start Reading", "開始讀取")) { model.startPendingReading() }.buttonStyle(PrimaryButtonStyle())
      }
    } else if let problem = statusProblem {
      Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
        .fixedSize(horizontal: false, vertical: true)
    } else {
      HStack(spacing: 8) {
        Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.accent)
        Text(searchableSummary)
        Spacer()
        if let date = model.lastScan {
          Text(text("Updated", "更新於") + " " + date.formatted(date: .omitted, time: .shortened))
            .font(.callout).foregroundStyle(.secondary)
            .help(
              text("Uses", "佔用") + " "
                + ByteCountFormatter.string(fromByteCount: model.indexBytes, countStyle: .file) + " "
                + text("on this Mac.", "空間。"))
        }
      }
    }
  }

  private var searchableSummary: String {
    model.searchableFiles == model.totalFiles
      ? text("\(fileCount(model.totalFiles, text)) ready to search", "\(fileCount(model.totalFiles, text)) 可搜尋")
      : text(
        "\(model.searchableFiles) of \(fileCount(model.totalFiles, text)) ready to search",
        "\(model.totalFiles) 個檔案中 \(model.searchableFiles) 個可搜尋")
  }

  private var statusProblem: String? {
    switch model.scanStatus {
    case "ready", "scanning", "", awaitingApprovalStatus, notDownloadedStatus: nil
    case "some folders unavailable":
      text("Some files or folders couldn't be opened.", "部分檔案或資料夾無法開啟。")
    case "low disk space":
      text(
        "Your Mac is almost full. Free up some space and reading continues by itself.",
        "Mac 儲存空間快滿了。清出空間後會自動繼續讀取。")
    default:
      text("Reading stopped early. It will continue by itself.", "讀取中斷了，稍後會自動繼續。")
    }
  }

  /// Field-specific search stays out of the way, collapsed, but is always there to switch.
  private var advancedOptions: some View {
    Card {
      Button {
        withAnimation(.easeOut(duration: 0.15)) { showsAdvancedOptions.toggle() }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .rotationEffect(.degrees(showsAdvancedOptions ? 90 : 0))
          Text(text("Advanced options", "進階選項")).font(.headline)
          Spacer()
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if showsAdvancedOptions {
        ForEach(optionalSubjectPacks, id: \.id) { pack in
          Divider()
          packRow(pack)
        }
        Divider()
        copyRestrictedRow
      }
    }
  }

  private func packRow(_ pack: SubjectPack) -> some View {
    HStack(alignment: .top, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text(text(pack.switchTitle, pack.chineseSwitchTitle))
        Text(text(pack.explanation, pack.chineseExplanation))
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      Spacer()
      if model.switchingPack == pack.id && model.isSwitchingPackSlowly {
        ProgressView().controlSize(.small)
      }
      Toggle(
        text(pack.switchTitle, pack.chineseSwitchTitle),
        isOn: Binding(
          get: { model.switchedOnPacks.contains(pack.id) },
          set: { model.requestSubjectPack(pack.id, on: $0) })
      )
      .toggleStyle(.switch).labelsHidden().disabled(model.isBusy)
    }
  }

  private var copyRestrictedRow: some View {
    let title = text("Read PDFs marked “no copying”", "讀取標示為不可複製的 PDF")
    return HStack(alignment: .top, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text(title)
        Text(
          text(
            "Some publishers don’t allow copying from their PDFs. Turn this on only if your research use is allowed.",
            "有些出版商不允許從 PDF 複製內容。請只在你的研究用途獲准時開啟。")
        ).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      Spacer()
      if model.isSwitchingCopyRestricted { ProgressView().controlSize(.small) }
      Toggle(
        title,
        isOn: Binding(
          get: { model.readsCopyRestricted },
          set: { switchingOn in
            if switchingOn { model.confirmingCopyRestricted = true } else { model.switchCopyRestrictedReading(on: false) }
          })
      )
      .toggleStyle(.switch).labelsHidden().disabled(model.isSwitchingCopyRestricted || model.switchingPack != nil)
    }
  }

  /// Offered beside the list, because few people would look for a switch in Advanced options.
  private var copyRestrictedNotice: some View {
    let count = model.copyRestrictedFileCount
    return HStack(spacing: 10) {
      Text(
        text(
          count == 1 ? "1 PDF is marked “no copying” by its publisher." : "\(count) PDFs are marked “no copying” by their publishers.",
          "\(count) 個 PDF 被出版商標示為不可複製。")
      ).fixedSize(horizontal: false, vertical: true)
      Spacer()
      if model.isSwitchingCopyRestricted { ProgressView().controlSize(.small) }
      Button(count == 1 ? text("Read It…", "讀取⋯") : text("Read Them…", "讀取⋯")) { model.confirmingCopyRestricted = true }
        .buttonStyle(SecondaryButtonStyle()).disabled(model.isSwitchingCopyRestricted)
    }
  }

  /// Online-only files are not read, because reading them would start a download nobody asked for.
  private var notDownloadedNotice: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: "icloud.and.arrow.down").foregroundStyle(Palette.warning)
      VStack(alignment: .leading, spacing: 6) {
        Text(text("Some files aren’t downloaded to this Mac", "部分檔案尚未下載到這部 Mac")).font(.headline)
        Text(
          text(
            "They are stored online only, so they can’t be searched. Download them to this Mac first, then click Check for New Files.",
            "這些檔案只存放在雲端，因此無法搜尋。請先把它們下載到這部 Mac，再按「檢查新檔案」。")
        ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Palette.warning.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
  }

  private var problemList: some View {
    let count = model.fileWarnings.count
    return DisclosureGroup {
      VStack(alignment: .leading, spacing: 8) {
        ForEach(model.fileWarnings, id: \.self) { warning in
          HStack(alignment: .firstTextBaseline) {
            Text(URL(fileURLWithPath: warning.path).lastPathComponent).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(plainReason(for: warning.message, text)).foregroundStyle(.secondary)
          }
        }
      }.font(.callout).padding(.top, 6)
    } label: {
      Text(text("\(fileCount(count, text)) can’t be searched", "\(count) 個檔案無法搜尋")).foregroundStyle(Palette.warning)
    }
  }
}

