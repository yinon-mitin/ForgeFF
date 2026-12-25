import AppKit
import OSLog
import Quartz
import SwiftUI
import UniformTypeIdentifiers

struct MainWindowView: View {
    @EnvironmentObject private var queueStore: JobQueueStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var commandHandler: AppCommandHandler
    @EnvironmentObject private var appDelegate: ForgeFFAppDelegate
    @EnvironmentObject private var updateService: AppUpdateService

    @ObservedObject var viewModel: QueueViewModel

    @State private var isFileImporterPresented = false
    @State private var isDropTargeted = false
    @State private var isClearConfirmationPresented = false
    @State private var isAboutPresented = false
    @State private var inspectedFailureJobID: UUID?
    @State private var splitViewVisibility: NavigationSplitViewVisibility = .all
    @State private var quickLookKeyMonitor: Any?
    @State private var updatePromptRelease: AppUpdateService.ReleaseInfo?
    @StateObject private var quickLookController = QueueQuickLookController()
    private let logger = Logger(subsystem: "com.yinonmitin.ForgeFF", category: "drop")

    var body: some View {
        NavigationSplitView(columnVisibility: $splitViewVisibility) {
            PresetOptionsPanelView(
                viewModel: viewModel,
                isSidebarVisible: splitViewVisibility != .detailOnly && !isAboutPresented
            )
                .navigationSplitViewColumnWidth(min: 220, ideal: 300, max: 360)
        } detail: {
            HSplitView {
                VStack(spacing: 0) {
                    QueueListView(
                        viewModel: viewModel,
                        isDropTargeted: $isDropTargeted,
                        inspectedFailureJobID: $inspectedFailureJobID,
                        onAddFiles: { isFileImporterPresented = true },
                        onAddFolder: chooseFolder
                    )
                    .onDrop(
                        of: [
                            UTType.fileURL.identifier,
                            UTType.movie.identifier,
                            UTType.video.identifier,
                            UTType.audio.identifier
                        ],
                        isTargeted: $isDropTargeted,
                        perform: handleDrop
                    )
                    Divider()
                    footer
                }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)

                if let inspectedFailureJob {
                    QueueFailureInspectorView(
                        job: inspectedFailureJob,
                        onClose: { inspectedFailureJobID = nil },
                        onRetry: {
                            inspectedFailureJobID = nil
                            queueStore.retry(jobID: inspectedFailureJob.id)
                            viewModel.refreshDraftOptions()
                        },
                        onOpenSource: { queueStore.openSource(for: inspectedFailureJob.id) },
                        onRevealOutput: { queueStore.revealOutput(for: inspectedFailureJob.id) },
                        onOpenOutputFolder: { queueStore.openOutputFolder(for: inspectedFailureJob.id) }
                    )
                    .frame(minWidth: 0, idealWidth: 320, maxWidth: 420, maxHeight: .infinity)
                }
            }
            .id(inspectorLayoutIdentity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            toolbarContent
        }
        .sheet(isPresented: $isAboutPresented) {
            AboutForgeFFView {
                isAboutPresented = false
            }
            .environmentObject(updateService)
            .frame(width: 520)
            .padding(8)
        }
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: JobQueueStore.supportedImportContentTypes,
            allowsMultipleSelection: true
        ) { result in
            if case let .success(urls) = result {
                queueStore.addFiles(urls: urls)
                viewModel.refreshDraftOptions()
            }
        }
        .onOpenURL { openFromFinder(urls: [$0]) }
        .confirmationDialog("Clear Entire Queue?", isPresented: $isClearConfirmationPresented, titleVisibility: .visible) {
            Button("Clear Entire Queue", role: .destructive) {
                queueStore.clearAllItems()
                viewModel.selectedJobIDs.removeAll()
                inspectedFailureJobID = nil
                viewModel.refreshDraftOptions()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes queued, completed, failed, and cancelled items. Running work will be stopped.")
        }
        .sheet(isPresented: $settingsStore.shouldShowFFmpegSetup) {
            FFmpegSetupView()
                .environmentObject(settingsStore)
                .frame(minWidth: 520, minHeight: 360)
        }
        .alert("ForgeFF", isPresented: Binding(
            get: { queueStore.alertMessage != nil },
            set: { if !$0 { queueStore.alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(queueStore.alertMessage ?? "")
        }
        .onAppear {
            settingsStore.refreshBinaryDetection()
            wireCommandHandlers()
            installQuickLookMonitorIfNeeded()
            openFromFinder(urls: appDelegate.consumePendingOpenURLs())
        }
        .task {
            await updateService.checkForUpdates()
        }
        .onReceive(NotificationCenter.default.publisher(for: .forgeFFOpenFiles)) { _ in
            openFromFinder(urls: appDelegate.consumePendingOpenURLs())
        }
        .onReceive(updateService.$state) { state in
            if case let .available(release) = state {
                updatePromptRelease = release
            }
        }
        .alert(item: $updatePromptRelease) { release in
            Alert(
                title: Text("ForgeFF Update Available"),
                message: Text("Version \(release.version) is available from GitHub Releases."),
                primaryButton: .default(Text("Update Now")) {
                    Task { await updateService.downloadAndInstall() }
                },
                secondaryButton: .cancel(Text("Later"))
            )
        }
        .onDisappear {
            removeQuickLookMonitor()
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button(queueStore.acceptsLiveQueueAdditions ? "Add Files to Queue…" : "Add Files…") {
                    isFileImporterPresented = true
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button(queueStore.acceptsLiveQueueAdditions ? "Add Folder to Queue…" : "Add Folder…") {
                    chooseFolder()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                    Text(queueStore.acceptsLiveQueueAdditions ? "Add to Queue…" : "Add…")
                }
            }
            .help(queueStore.acceptsLiveQueueAdditions ? "Add files behind the jobs already in progress." : "Add files or a folder.")

            Button("Output Folder") {
                queueStore.chooseOutputDirectory()
            }

            Button(queueStore.startButtonTitle(selectedJobIDs: viewModel.selectedJobIDs)) {
                queueStore.startOrResume(selectedJobIDs: viewModel.selectedJobIDs)
            }
            .disabled(
                !settingsStore.hasRequiredBinaries ||
                !queueStore.canStartOrResume(selectedJobIDs: viewModel.selectedJobIDs) ||
                viewModel.hasInvalidCustomInputs ||
                FFmpegCommandBuilder.validateCustomCommandTemplate(
                    viewModel.draftOptions.effectiveCustomCommandTemplate,
                    enabled: viewModel.draftOptions.isCustomCommandEnabled
                ).errorMessage != nil
            )

            Button("Pause") {
                queueStore.pauseCurrentJob()
            }
            .disabled(!queueStore.canPause)

            Button("Cancel") {
                queueStore.cancelCurrentJob(selectedJobIDs: viewModel.selectedJobIDs)
            }
            .disabled(!queueStore.canCancel(selectedJobIDs: viewModel.selectedJobIDs))

            Menu {
                Button("Clear Finished Results") {
                    queueStore.clearCompletedResults()
                    reconcileSelectionAfterClear()
                }
                .disabled(!queueStore.hasCompletedResults)

                Divider()

                Button("Clear Entire Queue…", role: .destructive) {
                    isClearConfirmationPresented = true
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "trash")
                    Text("Clear Finished")
                }
            }
            .disabled(queueStore.jobs.isEmpty)
            .help("Remove completed, failed, and cancelled results, or clear the entire queue from the menu.")
        }

        ToolbarItem(placement: .automatic) {
            if !settingsStore.hasRequiredBinaries {
                Button {
                    settingsStore.shouldShowFFmpegSetup = true
                } label: {
                    Label("FFmpeg Missing", systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.orange)
                }
                .help("FFmpeg or FFprobe is not configured. Choose them in Advanced if auto-detection misses them.")
            }
        }
    }

    private var footer: some View {
        let summary = queueStore.footerSummary
        return HStack(spacing: 14) {
            Text("Input: \(FileSizeFormatterUtil.string(from: summary.totalInputSizeBytes))")
            Text("Elapsed: \(queueStore.queueElapsedDisplay)")
            if summary.failed > 0 {
                Button("Retry Failed") {
                    queueStore.retryFailedJobs()
                    viewModel.refreshDraftOptions()
                }
                .buttonStyle(.link)
            }
            Spacer()
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func wireCommandHandlers() {
        commandHandler.onAddFiles = { isFileImporterPresented = true }
        commandHandler.onAddFolder = { chooseFolder() }
        commandHandler.onStartOrResume = { queueStore.startOrResume(selectedJobIDs: viewModel.selectedJobIDs) }
        commandHandler.onToggleStartPause = {
            if queueStore.queueState == .running {
                queueStore.pauseCurrentJob()
            } else {
                queueStore.startOrResume(selectedJobIDs: viewModel.selectedJobIDs)
            }
        }
        commandHandler.onCancelQueue = { queueStore.cancelCurrentJob(selectedJobIDs: viewModel.selectedJobIDs) }
        commandHandler.onRemoveSelected = { viewModel.removeSelectedJobs() }
        commandHandler.onCopySelected = { copySelectedFile() }
        commandHandler.onPasteFiles = { pasteFilesIntoQueue() }
        commandHandler.onCutCompletedOutput = { cutCompletedOutput() }
        commandHandler.onClearQueue = { isClearConfirmationPresented = true }
        commandHandler.onClearCompleted = {
            queueStore.clearCompletedResults()
            reconcileSelectionAfterClear()
        }
        commandHandler.onShowAbout = {
            withAnimation(.easeOut(duration: 0.18)) {
                isAboutPresented = true
            }
        }
    }

    private func openFromFinder(urls: [URL]) {
        let fileURLs = urls.filter { $0.isFileURL && !$0.hasDirectoryPath }
        guard !fileURLs.isEmpty else { return }
        let addedJobIDs = queueStore.addFiles(urls: fileURLs, outputBesideSource: true)
        guard !addedJobIDs.isEmpty else { return }
        viewModel.selectedJobIDs = Set(addedJobIDs)
        viewModel.refreshDraftOptions()
        NSApp.activate(ignoringOtherApps: true)
    }

    private var inspectedFailureJob: VideoJob? {
        guard let inspectedFailureJobID,
              let job = queueStore.jobs.first(where: { $0.id == inspectedFailureJobID }),
              job.status == .failed || job.status == .cancelled else {
            return nil
        }
        return job
    }

    private var inspectorLayoutIdentity: String {
        inspectedFailureJob.map { "failure-\($0.id.uuidString)" } ?? "queue-only"
    }

    private func reconcileSelectionAfterClear() {
        let validIDs = Set(queueStore.jobs.map(\.id))
        viewModel.selectedJobIDs.formIntersection(validIDs)
        if let inspectedFailureJobID, !validIDs.contains(inspectedFailureJobID) {
            self.inspectedFailureJobID = nil
        }
        viewModel.refreshDraftOptions()
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.folder]
        panel.prompt = queueStore.acceptsLiveQueueAdditions ? "Add to Queue" : "Add"
        if panel.runModal() == .OK, let url = panel.url {
            queueStore.addFolder(url: url)
            viewModel.refreshDraftOptions()
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    if let errorItem = item as? NSError {
                        logger.error("Drop fileURL load error: \(errorItem.localizedDescription, privacy: .public)")
                        return
                    }
                    guard let url = droppedURL(from: item) else {
                        logger.error("Drop item could not be converted to file URL.")
                        return
                    }
                    handleDroppedURL(url)
                }
                continue
            }

            if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                provider.loadInPlaceFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, _, error in
                    if let error {
                        logger.error("Drop movie load error: \(error.localizedDescription, privacy: .public)")
                    }
                    guard let url else { return }
                    handleDroppedURL(url)
                }
                continue
            }

            if provider.hasItemConformingToTypeIdentifier(UTType.audio.identifier) {
                provider.loadInPlaceFileRepresentation(forTypeIdentifier: UTType.audio.identifier) { url, _, error in
                    if let error {
                        logger.error("Drop audio load error: \(error.localizedDescription, privacy: .public)")
                    }
                    guard let url else { return }
                    handleDroppedURL(url)
                }
            }
        }
        return true
    }

    private func droppedURL(from item: NSSecureCoding?) -> URL? {
        if let data = item as? Data {
            return URL(dataRepresentation: data, relativeTo: nil)
        }
        if let nsURL = item as? NSURL {
            return nsURL as URL
        }
        if let string = item as? String,
           let parsed = URL(string: string),
           parsed.isFileURL {
            return parsed
        }
        return nil
    }

    private func handleDroppedURL(_ url: URL) {
        DispatchQueue.main.async {
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            if isDirectory.boolValue {
                queueStore.addFolder(url: url)
            } else {
                queueStore.addFiles(urls: [url])
            }
            viewModel.refreshDraftOptions()
        }
    }

    private func installQuickLookMonitorIfNeeded() {
        guard quickLookKeyMonitor == nil else { return }
        quickLookKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let window = NSApp.keyWindow, window.isKeyWindow else { return event }
            guard !isEditingText(window.firstResponder) else { return event }

            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if modifiers == [.command] {
                switch event.keyCode {
                case 8: // C — copy selected source/output URLs
                    commandHandler.triggerCopySelected()
                    return nil
                case 9: // V — add file URLs from the pasteboard to the queue
                    commandHandler.triggerPasteFiles()
                    return nil
                default:
                    break
                }
            }

            guard event.keyCode == 49 else { return event }
            if presentQuickLookForSelection() {
                return nil
            }

            // Do not let Space activate a focused row control such as Remove.
            // Space is a preview affordance in the queue, not a destructive action.
            return viewModel.selectedJobIDs.isEmpty ? event : nil
        }
    }

    private func removeQuickLookMonitor() {
        if let quickLookKeyMonitor {
            NSEvent.removeMonitor(quickLookKeyMonitor)
            self.quickLookKeyMonitor = nil
        }
    }

    private func copySelectedFile() {
        let urls = viewModel.selectedJobs.map(\.previewURL)
        guard !urls.isEmpty else { return }
        writeFileURLsToPasteboard(urls)
    }

    private func cutCompletedOutput() {
        let urls = viewModel.selectedJobs.compactMap { job in
            job.status == .completed ? job.result?.outputURL : nil
        }
        guard !urls.isEmpty else { return }
        writeFileURLsToPasteboard(urls)
    }

    private func writeFileURLsToPasteboard(_ urls: [URL]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
    }

    private func pasteFilesIntoQueue() {
        let objects = NSPasteboard.general.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [NSURL] ?? []
        let files = objects.compactMap { $0 as URL? }.filter { $0.isFileURL && !$0.hasDirectoryPath }
        guard !files.isEmpty else { return }
        queueStore.addFiles(urls: files)
        viewModel.refreshDraftOptions()
    }

    private func presentQuickLookForSelection() -> Bool {
        let selectedCompletedJobs = queueStore.jobs.filter { job in
            viewModel.selectedJobIDs.contains(job.id) && job.status == .completed
        }

        guard !selectedCompletedJobs.isEmpty else { return false }

        let urls = selectedCompletedJobs.compactMap(\.result?.outputURL).filter {
            FileManager.default.fileExists(atPath: $0.path)
        }
        guard !urls.isEmpty else {
            queueStore.alertMessage = "Output file not found."
            return true
        }

        quickLookController.present(urls: urls)
        return true
    }

    private func isEditingText(_ responder: AnyObject?) -> Bool {
        guard let textView = responder as? NSTextView else { return false }
        return textView.isEditable
    }

}

@MainActor
private final class QueueQuickLookController: NSObject, ObservableObject, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    private var previewItems: [NSURL] = []

    func present(urls: [URL]) {
        previewItems = urls.map { $0 as NSURL }
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewItems.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        previewItems[index]
    }
}

private struct FFmpegSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settingsStore: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("FFmpeg not found")
                .font(.title2.weight(.semibold))

            Text("ForgeFF needs both ffmpeg and ffprobe configured before any conversion can run. You can install FFmpeg with Homebrew or choose existing binaries manually.")
                .foregroundStyle(.secondary)

            HStack(spacing: 16) {
                Button {
                    settingsStore.copyHomebrewInstallCommand()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Install with Homebrew")
                            .font(.headline)
                        Text("Copies: brew install ffmpeg")
                            .font(.caption)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    settingsStore.chooseMissingBinary()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Choose Binary…")
                            .font(.headline)
                        Text("Pick missing ffmpeg/ffprobe path")
                            .font(.caption)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .buttonStyle(.bordered)
            }

            GroupBox("Detected hints") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(hints, id: \.self) { hint in
                        Text("• \(hint)")
                            .font(.callout)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }

            Spacer()

            HStack {
                Button("Quit ForgeFF") {
                    NSApp.terminate(nil)
                }
                .keyboardShortcut("q", modifiers: [.command])

                Button("Close") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button("Retry Detection") {
                    settingsStore.refreshBinaryDetection()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
    }

    private var hints: [String] {
        var lines: [String] = []
        if settingsStore.ffmpegURL == nil {
            lines.append("ffmpeg binary is missing.")
        }
        if settingsStore.ffprobeURL == nil {
            lines.append("ffprobe binary is missing.")
        }
        lines.append(contentsOf: settingsStore.ffmpegHints)
        return lines.isEmpty ? ["No known FFmpeg installation was discovered."] : lines
    }
}

struct RootView: View {
    @ObservedObject var viewModel: QueueViewModel

    var body: some View {
        MainWindowView(viewModel: viewModel)
    }
}
