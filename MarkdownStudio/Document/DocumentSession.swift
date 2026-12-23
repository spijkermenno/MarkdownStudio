#if os(macOS)
import AppKit
#endif
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Per-window state: the editor and preview controllers, view mode, outline,
/// statistics and the glue between them (scroll sync, task toggles, …).
@Observable
final class DocumentSession {
    var viewMode: ViewMode
    var splitOrientation: SplitOrientation
    var zoom: Double = 1 {
        didSet { preview.zoom = zoom }
    }
    var syncScroll = true
    var distractionFree = false
    var isShowingGoToLine = false
    /// The Pro feature the user asked for; shows the unlock screen.
    var lockedFeature: ProFeature?
    /// Goes up after each successful export, a good moment to ask for a rating.
    private(set) var reviewMoments = 0
    @ObservationIgnored private var afterUnlock: (() -> Void)?
    var toast: Toast?
    /// The pointer is over the toast; it stays until the pointer leaves.
    var isToastHovered = false
    var sidebarTab: SidebarTab = .outline
    /// An untitled document created for the open folder (e.g. an empty folder).
    var createdInWorkspace = false
    /// The folder tree appears only for documents inside the open folder.
    var isInWorkspace: Bool {
        #if os(macOS)
        let workspace = Workspace.shared
        return workspace.rootURL != nil && ((fileURL == nil && createdInWorkspace) || workspace.contains(fileURL))
        #else
        // Folders are browsed in the system document browser on iPhone and iPad.
        false
        #endif
    }
    /// Incremented to ask the window to show the sidebar / focus folder search.
    var sidebarRequest = 0
    var searchFocusRequest = 0
    private(set) var problems: [DocumentProblem] = []
    /// The current step of the onboarding tour, if this window is running it.
    private(set) var tourStep: Int?
    var tourTarget: TourTarget { tourStep.map { TourStep.all[$0].target } ?? .none }
    @ObservationIgnored var checkDocument = true {
        didSet { if !checkDocument { problems = []; editor.showProblems([]) } else { scheduleAnalysis(editor.text, delay: 0) } }
    }

    /// The word goal for this document (front matter `goal:` or a per-file setting).
    private(set) var goal: Int?
    private(set) var wordsToday = 0
    @ObservationIgnored private var sessionGoal: Int?
    @ObservationIgnored private let untitledKey = "untitled-" + UUID().uuidString
    @ObservationIgnored private var hasAnalyzed = false
    /// The text the current problem list was computed for.
    @ObservationIgnored private var analyzedText = ""

    private(set) var outline: [OutlineItem] = []
    private(set) var statistics = DocumentStatistics()
    private(set) var cursorLine = 0
    private(set) var cursorColumn = 0
    private(set) var selectionLength = 0
    /// Drives the template suggestions shown in an empty document.
    private(set) var isEmpty = true

    #if os(iOS)
    /// The keyboard is up for the editor.
    private(set) var isEditing = false
    /// An exported file for the share sheet.
    var sharedFile: SharedFile?
    var isExporting = false
    var isPresentingSlides = false
    /// The name the app gave the file; while it has it, it follows the title.
    @ObservationIgnored private var automaticName: String?
    @ObservationIgnored private var requestedName: String?
    @ObservationIgnored private var isRenaming = false
    @ObservationIgnored private var hasCheckedName = false
    @ObservationIgnored private var namingTask: Task<Void, Never>?
    #endif

    var fileURL: URL? {
        didSet { updateFileURL() }
    }
    /// The document's folder when the app may read it, for images, link checks
    /// and file suggestions. In the sandbox that is often only the document itself.
    @ObservationIgnored private var documentDirectory: URL? {
        didSet {
            #if os(macOS)
            let missing = fileURL != nil && documentDirectory == nil
            if needsFolderAccess != missing { needsFolderAccess = missing }
            #endif
        }
    }

    #if os(macOS)
    /// The document is saved but the sandbox doesn't let the app read its
    /// folder, so images and links next to it don't work yet.
    private(set) var needsFolderAccess = false
    @ObservationIgnored nonisolated(unsafe) private var folderAccessObserver: NSObjectProtocol?
    #endif

    #if os(macOS)
    @ObservationIgnored weak var window: NSWindow? {
        didSet { if window !== oldValue { updateTabBar() } }
    }
    #endif
    /// Writes edits back into the SwiftUI document.
    @ObservationIgnored var onTextChange: ((String) -> Void)?
    @ObservationIgnored var previewConfiguration = PreviewConfiguration()

    @ObservationIgnored private let initialText: String
    @ObservationIgnored private var renderTask: Task<Void, Never>?
    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    @ObservationIgnored private var fileWatcher: FileWatcher?

    // The AppKit views are created lazily: SwiftUI may construct throwaway
    // sessions while initialising views, and those shouldn't spin up web views.
    @ObservationIgnored private(set) lazy var editor: EditorController = makeEditor()
    @ObservationIgnored private(set) lazy var preview: PreviewController = makePreview()

    init(text: String, fileURL: URL?, viewMode: ViewMode, splitOrientation: SplitOrientation) {
        initialText = text
        self.fileURL = fileURL
        self.viewMode = viewMode
        self.splitOrientation = splitOrientation
        documentDirectory = Self.readableDirectory(of: fileURL)
        #if os(macOS)
        // Property observers don't run in init.
        needsFolderAccess = fileURL != nil && documentDirectory == nil
        #endif
    }

    private static func readableDirectory(of fileURL: URL?) -> URL? {
        guard let directory = fileURL?.deletingLastPathComponent() else { return nil }
        #if os(macOS)
        // Folders granted in an earlier launch become readable once their bookmarks resolve.
        _ = FolderAccess.shared
        #endif
        return (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) != nil ? directory : nil
    }

    #if os(macOS)
    deinit {
        if let folderAccessObserver { NotificationCenter.default.removeObserver(folderAccessObserver) }
    }

    /// Asks for access to the document's folder. Every window whose folder
    /// becomes readable then shows its images and checks its links.
    func allowFolderAccess() {
        guard let folder = fileURL?.deletingLastPathComponent() else { return }
        FolderAccess.shared.requestAccess(to: folder)
    }

    private func observeFolderAccess() {
        guard folderAccessObserver == nil else { return }
        folderAccessObserver = NotificationCenter.default.addObserver(
            forName: FolderAccess.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.folderAccessDidChange() }
        }
    }

    private func folderAccessDidChange() {
        guard needsFolderAccess, let directory = Self.readableDirectory(of: fileURL) else { return }
        documentDirectory = directory
        preview.documentDirectory = directory
        // Images that failed without access are cached as broken; load the page again.
        preview.reload()
        scheduleAnalysis(editor.text, delay: 0)
    }
    #endif

    /// Called once the window appears; computes the outline and statistics.
    func start() {
        isEmpty = editor.text.isEmpty
        scheduleAnalysis(editor.text, delay: 0)
        #if os(macOS)
        if fileURL == nil, WorkspaceNavigator.nextUntitledBelongsToWorkspace {
            WorkspaceNavigator.nextUntitledBelongsToWorkspace = false
            createdInWorkspace = true
        }
        watchFile()
        WorkspaceNavigator.register(self, for: fileURL)
        observeFolderAccess()
        #else
        checkForAutomaticName()
        #endif
    }

    private func makeEditor() -> EditorController {
        let editor = EditorController(text: initialText)
        editor.documentURL = fileURL
        editor.onTextChange = { [weak self] text in
            self?.textDidChange(text)
        }
        editor.onSelectionChange = { [weak self] line, column, length in
            self?.cursorLine = line
            self?.cursorColumn = column
            self?.selectionLength = length
        }
        editor.onScroll = { [weak self] line, atBottom in
            guard let self, syncScroll, viewMode == .split else { return }
            preview.scroll(toLine: line, atBottom: atBottom)
        }
        editor.htmlConverter = { [weak self] html in
            await self?.preview.markdown(fromHTML: html)
        }
        editor.textView.onPasteConverted = { [weak self, weak editor] in
            self?.showToast("Pasted as Markdown", systemImage: "doc.richtext", actionTitle: "Undo") {
                editor?.textView.undoManager?.undo()
            }
        }
        #if os(iOS)
        editor.onEditingChange = { [weak self] editing in
            self?.isEditing = editing
        }
        editor.onFormat = { [weak self] command in
            self?.perform(command)
        }
        editor.textView.onError = { [weak self] message in
            self?.showToast(message, systemImage: "exclamationmark.triangle")
        }
        #endif
        return editor
    }

    private func makePreview() -> PreviewController {
        let preview = PreviewController()
        preview.documentDirectory = documentDirectory
        // VoiceOver names the web area after the document instead of "Preview".
        preview.documentTitle = title
        preview.zoom = zoom
        preview.configure(previewConfiguration)
        preview.render(editor.text)
        preview.onScroll = { [weak self] line, atBottom in
            guard let self, syncScroll, viewMode == .split else { return }
            editor.scroll(toLine: line, atBottom: atBottom)
        }
        // ⌘-click in the preview. Only moves the editor when it's already on
        // screen; reading in Preview mode never switches to the editor.
        preview.onReveal = { [weak self] line in
            guard let self, viewMode == .split else { return }
            editor.reveal(line: line)
        }
        preview.onToggleTask = { [weak self] line in
            self?.editor.toggleTask(atLine: line)
        }
        #if os(macOS)
        preview.onOpenDocument = { url, anchor in
            WorkspaceNavigator.open(url, anchor: anchor)
        }
        #else
        // iOS apps can't open another document by path; the browser can.
        preview.onOpenDocument = { [weak self] url, _ in
            self?.showToast("Open “\(url.lastPathComponent)” from the document browser.", systemImage: "doc.text.magnifyingglass")
        }
        #endif
        return preview
    }

    private func updateFileURL() {
        // A goal set before the first save now belongs to the file.
        if let url = fileURL, let goal = sessionGoal {
            WritingGoal.store(goal, for: url)
            sessionGoal = nil
        }
        documentDirectory = Self.readableDirectory(of: fileURL)
        editor.documentURL = fileURL
        preview.documentDirectory = documentDirectory
        preview.documentTitle = title
        preview.render(editor.text)
        #if os(macOS)
        watchFile()
        WorkspaceNavigator.register(self, for: fileURL)
        #else
        checkForAutomaticName()
        #endif
    }

    #if os(macOS)
    // MARK: - Changes made by other apps

    private func watchFile() {
        fileWatcher = fileURL.map { url in
            FileWatcher(url: url) { [weak self] in self?.fileDidChangeOnDisk() }
        }
    }

    /// Reloads the document when another app changed the file. If there are
    /// unsaved edits here as well, nothing is reloaded: the standard macOS
    /// "changed by another application" dialog appears on the next save.
    private func fileDidChangeOnDisk() {
        guard let url = fileURL,
              let data = try? Data(contentsOf: url),
              let diskText = try? MarkdownDocument.decode(data),
              diskText != editor.text,                       // ignores our own saves
              let document = NSDocumentController.shared.document(for: url),
              !document.isDocumentEdited
        else { return }
        do {
            // Reverting through NSDocument keeps its modification date in sync,
            // so the next autosave doesn't report a conflict.
            try document.revert(toContentsOf: url, ofType: document.fileType ?? UTType.markdownDocument.identifier)
        } catch {
            return
        }
        onTextChange?(diskText)
        documentTextChanged(diskText)
    }
    #endif

    // MARK: - Text flow

    var text: String { editor.text }

    var title: String {
        #if os(macOS)
        fileURL?.deletingPathExtension().lastPathComponent ?? window?.title ?? "Untitled"
        #else
        fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
        #endif
    }

    private func textDidChange(_ text: String) {
        if isEmpty != text.isEmpty { isEmpty = text.isEmpty }
        onTextChange?(text)
        scheduleRender(text)
        scheduleAnalysis(text)
        #if os(iOS)
        scheduleNameUpdate()
        #endif
    }

    /// Called when the document changed outside the editor (revert, versions).
    func documentTextChanged(_ text: String) {
        guard text != editor.text else { return }
        editor.setText(text)
        if isEmpty != text.isEmpty { isEmpty = text.isEmpty }
        scheduleRender(text)
        scheduleAnalysis(text)
    }

    private func scheduleRender(_ text: String) {
        renderTask?.cancel()
        // Small documents render almost immediately; large ones wait for a pause in typing.
        let delay = (text as NSString).length > 50_000 ? 250 : 60
        renderTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled else { return }
            self?.preview.render(text)
        }
    }

    private func scheduleAnalysis(_ text: String, delay: Int = 300) {
        analysisTask?.cancel()
        analysisTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled, let self else { return }
            let directory = self.documentDirectory
            let check = self.checkDocument
            let (outline, statistics, problems) = await Task.detached(priority: .utility) {
                (OutlineParser.parse(text), DocumentStatistics(text),
                 check ? DocumentChecker.check(text, documentDirectory: directory) : [])
            }.value
            guard !Task.isCancelled else { return }
            let previousWords = self.statistics.words
            if self.outline != outline { self.outline = outline }
            if self.statistics != statistics { self.statistics = statistics }
            self.updateGoal(text: text, previousWords: previousWords)
            if self.problems != problems { self.problems = problems }
            self.analyzedText = text
            // Only underline when the text hasn't moved on since the check started.
            if self.editor.text == text { self.editor.showProblems(problems) }
        }
    }

    // MARK: - Document check

    func select(_ problem: DocumentProblem) {
        if viewMode == .preview { viewMode = .split }
        // Ranges can be slightly out of date; the line number is the stable part.
        if editor.text == analyzedText {
            editor.select(problem.range)
        } else {
            editor.reveal(line: problem.line)
        }
    }

    /// The problem's fix is recomputed on the current text: the list can be a
    /// few hundred milliseconds older than the text, and stale ranges would
    /// edit the wrong characters (or fall outside the text).
    func fix(_ problem: DocumentProblem) {
        let current = DocumentChecker.check(editor.text, documentDirectory: documentDirectory)
        guard let fresh = current.first(where: { $0.message == problem.message && $0.line == problem.line })
                ?? current.first(where: { $0.message == problem.message }),
              let fix = fresh.fix
        else {
            scheduleAnalysis(editor.text, delay: 0)
            return
        }
        if viewMode == .preview { viewMode = .split }
        editor.apply(fix.edit, actionName: fix.title)
    }

    // MARK: - Sidebar

    func showSidebar(_ tab: SidebarTab) {
        sidebarTab = tab
        sidebarRequest += 1
        if tab == .search { searchFocusRequest += 1 }
    }

    #if os(macOS)
    // MARK: - Tabs

    /// Folder windows always show their tab bar, so it's clear files open as tabs.
    /// They get their own tabbing identifier because AppKit remembers tab bar
    /// visibility per identifier, and single documents shouldn't inherit it.
    func updateTabBar() {
        guard let window else { return }
        if originalTabbingIdentifier == nil { originalTabbingIdentifier = window.tabbingIdentifier }
        // A new document from the tab bar's + button belongs to the folder too.
        if fileURL == nil, !createdInWorkspace, Workspace.shared.rootURL != nil,
           window.tabbedWindows?.contains(where: { other in
               other !== window && WorkspaceNavigator.openSessions.contains { $0.window === other && $0.isInWorkspace }
           }) == true {
            createdInWorkspace = true
        }
        let showsTabs = isInWorkspace
        let isTabBarVisible = window.tabGroup?.isTabBarVisible ?? false
        if showsTabs {
            window.tabbingIdentifier = Self.workspaceTabbingIdentifier
            if !isTabBarVisible { window.toggleTabBar(nil) }
        } else if window.tabbingIdentifier == Self.workspaceTabbingIdentifier {
            // Out of the folder (closed, or the file moved out): back to a plain window.
            if isTabBarVisible, (window.tabbedWindows?.count ?? 1) <= 1 { window.toggleTabBar(nil) }
            window.tabbingIdentifier = originalTabbingIdentifier ?? ""
        }
    }

    private static let workspaceTabbingIdentifier = "MarkdownStudio.workspace"
    @ObservationIgnored private var originalTabbingIdentifier: String?
    #endif

    // MARK: - Tour

    func startTour() {
        TourStep.activeSession = self
        tourStep = 0
        TourStep.all[0].prepare(self)
    }

    func moveTour(by offset: Int) {
        guard let step = tourStep else { return }
        let next = max(0, min(step + offset, TourStep.all.count - 1))
        TourStep.all[next].prepare(self)
        tourStep = next
    }

    /// Finishing the last step completes onboarding; closing the tour early doesn't.
    func endTour(completed: Bool) {
        tourStep = nil
        if TourStep.activeSession === self { TourStep.activeSession = nil }
        if completed {
            Onboarding.markCompleted()
            showToast("Tour finished. Restart it any time in Settings → General.", systemImage: "checkmark.seal")
        }
    }

    // MARK: - Pro

    /// Runs the action when Pro is unlocked; otherwise shows the unlock screen
    /// and runs it after a purchase.
    func requirePro(_ feature: ProFeature, store: ProStore = .shared, _ action: @escaping () -> Void) {
        if store.isUnlocked {
            action()
        } else {
            afterUnlock = action
            lockedFeature = feature
        }
    }

    /// The unlock screen closed: carry on with what was asked for if Pro was bought.
    func finishUnlock(store: ProStore = .shared) {
        let action = afterUnlock
        afterUnlock = nil
        if store.isUnlocked { action?() }
    }

    func exportFinished() {
        ReviewPrompt.recordExport()
        reviewMoments += 1
    }

    // MARK: - Presentation

    #if os(macOS)
    func startPresentation(separator: SlideSeparator) {
        requirePro(.slides) { [self] in
            PresentationController.start(markdown: editor.text, documentURL: fileURL, configuration: previewConfiguration,
                                         separator: separator, from: window)
        }
    }

    func exportSlidesPDF(separator: SlideSeparator) {
        requirePro(.slides) { [self] in
            Task {
                let saved = await PresentationController.exportPDF(markdown: editor.text, title: title, documentURL: fileURL,
                                                                   configuration: previewConfiguration, separator: separator,
                                                                   window: window)
                if saved { exportFinished() }
            }
        }
    }
    #else
    func startPresentation(separator: SlideSeparator) {
        editor.textView.resignFirstResponder()
        requirePro(.slides) { [self] in isPresentingSlides = true }
    }

    func exportSlidesPDF(separator: SlideSeparator) {
        requirePro(.slides) { [self] in
            let markdown = editor.text, title = title, url = fileURL, configuration = previewConfiguration
            share {
                try await SlideShowView.pdfFile(markdown: markdown, title: title, documentURL: url,
                                                configuration: configuration, separator: separator)
            }
        }
    }

    /// The slides' folder for images, when the app may read it.
    var slidesDirectory: URL? { documentDirectory }

    /// Fills an empty document with a template (one undo step).
    func insertTemplate(_ text: String) {
        if viewMode == .preview { viewMode = .split }
        editor.insert(text, actionName: "Insert Template")
    }

    // MARK: - Naming documents

    /// A new document is renamed to a timestamp right away, and from then on
    /// follows its title, until the user gives it a name of their own.
    private func checkForAutomaticName() {
        guard !hasCheckedName, let url = fileURL else { return }
        hasCheckedName = true
        let name = url.deletingPathExtension().lastPathComponent
        // "Untitled" is localised, so a file created just now counts as new too.
        let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
        let isNew = initialText.isEmpty && created.map { $0.timeIntervalSinceNow > -60 } == true
        guard DocumentName.isUntitled(name) || DocumentName.isTimestamp(name) || isNew else { return }
        automaticName = name
        updateName()
    }

    /// Renames after a pause in typing, not on every keystroke.
    private func scheduleNameUpdate() {
        guard automaticName != nil else { return }
        namingTask?.cancel()
        namingTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.updateName()
        }
    }

    /// Renames the file after the title, or to a timestamp while there's no
    /// title yet, as long as it still has the name the app gave it.
    func updateName() {
        namingTask?.cancel()
        guard let automaticName, !isRenaming, let url = fileURL else { return }
        let current = url.deletingPathExtension().lastPathComponent
        guard current == automaticName else {
            // The user renamed it.
            self.automaticName = nil
            return
        }
        let wanted = DocumentName.suggested(from: editor.text)
            ?? (DocumentName.isTimestamp(current) ? current : DocumentName.timestamped())
        // A taken name comes back as "Plan 2"; don't ask for "Plan" again.
        guard wanted != current, wanted != requestedName else { return }
        requestedName = wanted
        isRenaming = true
        rename(url, to: wanted)
    }

    /// Moves the file within its folder, coordinated so the open document
    /// follows it. Where the app may only write the file itself (iCloud Drive,
    /// other apps' folders) that isn't allowed, and the document browser
    /// renames it instead. Neither numbers a taken name, so that's done here.
    private func rename(_ url: URL, to name: String, attempt: Int = 1, viaBrowser: Bool = false) {
        let proposed = attempt == 1 ? name : "\(name) \(attempt)"
        if viaBrowser {
            Self.renamingBrowser.renameDocument(at: url, proposedName: proposed) { newURL, _ in
                Task { @MainActor [weak self] in
                    if let newURL {
                        self?.didRename(url, to: newURL)
                    } else {
                        self?.renameFailed(url, to: name, attempt: attempt, viaBrowser: true)
                    }
                }
            }
            return
        }
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { Self.moveFile(url, toName: proposed) }.value
            switch result {
            case .moved(let newURL): self?.didRename(url, to: newURL)
            case .taken: self?.renameFailed(url, to: name, attempt: attempt, viaBrowser: false)
            case .notAllowed: self?.rename(url, to: name, attempt: attempt, viaBrowser: true)
            }
        }
    }

    private func didRename(_ url: URL, to newURL: URL) {
        isRenaming = false
        automaticName = newURL.deletingPathExtension().lastPathComponent
        if let goal = WritingGoal.storedGoal(for: url) {
            WritingGoal.store(nil, for: url)
            WritingGoal.store(goal, for: newURL)
        }
        fileURL = newURL
        // The title may have changed while renaming.
        updateName()
    }

    /// Most likely the name is taken.
    private func renameFailed(_ url: URL, to name: String, attempt: Int, viaBrowser: Bool) {
        if attempt < 10 {
            rename(url, to: name, attempt: attempt + 1, viaBrowser: viaBrowser)
        } else {
            // It can't be renamed where it is; leave it.
            isRenaming = false
            automaticName = nil
        }
    }

    nonisolated private enum MoveResult: Sendable {
        case moved(URL), taken, notAllowed
    }

    nonisolated private static func moveFile(_ url: URL, toName name: String) -> MoveResult {
        let destination = url.deletingLastPathComponent().appendingPathComponent(name)
            .appendingPathExtension(url.pathExtension.isEmpty ? "md" : url.pathExtension)
        var coordinationError: NSError?
        var moveError: Error?
        // The coordinator that moves the file must also announce the move, or
        // the open document (a file presenter) doesn't learn its new URL.
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: .forMoving,
                               writingItemAt: destination, options: .forReplacing,
                               error: &coordinationError) { from, to in
            coordinator.item(at: from, willMoveTo: to)
            do {
                try FileManager.default.moveItem(at: from, to: to)
                coordinator.item(at: from, didMoveTo: to)
            } catch {
                moveError = error
            }
        }
        if coordinationError == nil, moveError == nil { return .moved(destination) }
        return (moveError as? CocoaError)?.code == .fileWriteFileExists ? .taken : .notAllowed
    }

    /// One browser for all renames, as each one starts its own connection to
    /// the system's document service.
    private static let renamingBrowser = UIDocumentBrowserViewController(forOpening: [.markdownDocument])
    #endif

    // MARK: - Writing goal

    private func updateGoal(text: String, previousWords: Int) {
        let words = statistics.words
        let newGoal = WritingGoal.frontMatterGoal(in: text) ?? fileURL.flatMap(WritingGoal.storedGoal) ?? sessionGoal
        if hasAnalyzed, let newGoal, newGoal == goal, previousWords < newGoal, words >= newGoal {
            showToast("Goal reached: \(newGoal.formatted()) words", systemImage: "checkmark.circle.fill")
        }
        hasAnalyzed = true
        if goal != newGoal { goal = newGoal }
        let today = WritingGoal.wordsToday(current: words, for: fileURL?.standardizedFileURL.path ?? untitledKey)
        if wordsToday != today { wordsToday = today }
    }

    /// Whether the goal lives in the document's front matter.
    var goalIsInFrontMatter: Bool { WritingGoal.frontMatterGoal(in: editor.text) != nil }

    func setGoal(_ newGoal: Int?) {
        let text = editor.text
        if WritingGoal.frontMatterGoal(in: text) != nil, let edit = WritingGoal.frontMatterEdit(in: text, goal: newGoal) {
            editor.textView.applyKeepingSelection(edit)
            editor.textView.undoManager?.setActionName("Writing Goal")
        } else if let url = fileURL {
            WritingGoal.store(newGoal, for: url)
        } else {
            sessionGoal = newGoal
        }
        updateGoal(text: editor.text, previousWords: statistics.words)
    }

    // MARK: - Toasts

    struct Toast: Identifiable {
        let id = UUID()
        var message: String
        var systemImage: String
        var actionTitle: String?
        var action: (() -> Void)?
    }

    func showToast(_ message: String, systemImage: String = "info.circle", actionTitle: String? = nil, action: (() -> Void)? = nil) {
        let toast = Toast(message: message, systemImage: systemImage, actionTitle: actionTitle, action: action)
        self.toast = toast
        isToastHovered = false
        // Toasts are visual only, so VoiceOver hears them too.
        AccessibilitySupport.announce(message)
        Task { [weak self] in
            // More time for people listening to VoiceOver before the action disappears.
            try? await Task.sleep(for: .seconds(AccessibilitySupport.isVoiceOverRunning ? 10 : 4))
            while self?.toast?.id == toast.id, self?.isToastHovered == true {
                try? await Task.sleep(for: .seconds(0.5))
            }
            if self?.toast?.id == toast.id { self?.toast = nil }
        }
    }

    func applyPreviewConfiguration(_ configuration: PreviewConfiguration) {
        previewConfiguration = configuration
        preview.configure(configuration)
    }

    // MARK: - Commands

    func perform(_ command: FormatCommand) {
        if viewMode == .preview { viewMode = .split }
        editor.perform(command)
    }

    func jump(toLine line: Int) {
        if viewMode.showsEditor { editor.reveal(line: line) }
        if viewMode.showsPreview { preview.reveal(line: line) }
    }

    func goToLine(_ oneBasedLine: Int) {
        if viewMode == .preview { viewMode = .split }
        let line = max(0, min(oneBasedLine - 1, editor.lineIndex.lineCount - 1))
        editor.reveal(line: line)
        if viewMode.showsPreview { preview.reveal(line: line) }
    }

    func zoomIn() { zoom = min(3, (zoom * 10 + 1).rounded() / 10) }
    func zoomOut() { zoom = max(0.5, (zoom * 10 - 1).rounded() / 10) }
    func resetZoom() { zoom = 1 }

    #if os(macOS)
    func toggleDistractionFree() {
        distractionFree.toggle()
        guard let window else { return }
        let isFullScreen = window.styleMask.contains(.fullScreen)
        if distractionFree != isFullScreen { window.toggleFullScreen(nil) }
        if distractionFree, viewMode == .split { viewMode = .editor }
    }

    // MARK: - Export

    private var exportSource: ExportService.Source {
        ExportService.Source(markdown: editor.text, title: title, documentURL: fileURL,
                             configuration: previewConfiguration, window: window)
    }

    func exportHTML() {
        requirePro(.export) { [self] in
            Task { if await ExportService.exportHTML(exportSource) { exportFinished() } }
        }
    }

    func exportPDF() {
        requirePro(.export) { [self] in
            Task { if await ExportService.exportPDF(exportSource) { exportFinished() } }
        }
    }

    func printDocument() { Task { await ExportService.print(exportSource) } }
    func copyHTML() { Task { await ExportService.copyHTML(exportSource) } }
    func copyRichText() { Task { await ExportService.copyRichText(exportSource) } }
    #else
    // MARK: - Export

    private var exportSource: ExportService.Source {
        ExportService.Source(markdown: editor.text, title: title, documentURL: fileURL, configuration: previewConfiguration)
    }

    func exportHTML() {
        requirePro(.export) { [self] in
            let source = exportSource
            share { try await ExportService.htmlFile(source) }
        }
    }

    func exportPDF() {
        requirePro(.export) { [self] in
            let source = exportSource
            share { try await ExportService.pdfFile(source) }
        }
    }

    func printDocument() { Task { await ExportService.print(exportSource) } }

    func copyHTML() {
        Task {
            await ExportService.copyHTML(exportSource)
            showToast("Copied as HTML", systemImage: "doc.on.clipboard")
        }
    }

    func copyRichText() {
        Task {
            await ExportService.copyRichText(exportSource)
            showToast("Copied as rich text", systemImage: "doc.on.clipboard")
        }
    }

    /// Makes the file (rendering can take a moment), then opens the share sheet.
    private func share(_ makeFile: @escaping () async throws -> URL) {
        guard !isExporting else { return }
        isExporting = true
        Task {
            defer { isExporting = false }
            do {
                sharedFile = SharedFile(url: try await makeFile())
            } catch {
                showToast("Export failed: \(error.localizedDescription)", systemImage: "exclamationmark.triangle")
            }
        }
    }
    #endif
}

extension FocusedValues {
    @Entry var session: DocumentSession?
}
