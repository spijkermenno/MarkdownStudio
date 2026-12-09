#if os(macOS)
import AppKit

/// Folders the user has given the sandboxed app access to.
///
/// In the App Sandbox, opening a document grants access to that one file, not
/// to the folder around it. Images and links next to the document, pasted
/// images, link checking and the Open Folder workspace all need the folder.
/// Folders chosen in an open panel are kept as security-scoped bookmarks, so
/// the access survives a relaunch.
@MainActor
final class FolderAccess {
    static let shared = FolderAccess()
    /// Posted on the main queue after the user grants access to a folder.
    static let didChange = Notification.Name("FolderAccessDidChange")

    private static let bookmarksKey = "folderBookmarks"
    /// Oldest bookmarks are dropped beyond this many.
    private static let limit = 50

    private var bookmarks: [Data]
    private var accessing: [URL] = []

    private init() {
        bookmarks = UserDefaults.standard.array(forKey: Self.bookmarksKey) as? [Data] ?? []
        var kept: [Data] = []
        for data in bookmarks {
            var isStale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &isStale)
            else { continue }
            if url.startAccessingSecurityScopedResource() { accessing.append(url.standardizedFileURL) }
            if isStale, let fresh = try? url.bookmarkData(options: .withSecurityScope) {
                kept.append(fresh)
            } else {
                kept.append(data)
            }
        }
        if kept != bookmarks {
            bookmarks = kept
            UserDefaults.standard.set(kept, forKey: Self.bookmarksKey)
        }
    }

    /// Whether the app can list the contents of `folder`.
    nonisolated static func canRead(_ folder: URL) -> Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil
    }

    /// Keeps access to a folder the user just chose, for this and later launches.
    func remember(_ folder: URL) {
        let folder = folder.standardizedFileURL
        guard !accessing.contains(folder),
              let data = try? folder.bookmarkData(options: .withSecurityScope)
        else { return }
        if folder.startAccessingSecurityScopedResource() { accessing.append(folder) }
        bookmarks.append(data)
        if bookmarks.count > Self.limit { bookmarks.removeFirst(bookmarks.count - Self.limit) }
        UserDefaults.standard.set(bookmarks, forKey: Self.bookmarksKey)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// Asks the user to grant access to `folder` (or a folder that contains it).
    /// Returns true when the app can read `folder` afterwards.
    @discardableResult
    func requestAccess(to folder: URL) -> Bool {
        if Self.canRead(folder) { return true }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.prompt = "Allow Access"
        panel.message = "Allow Markdown Studio to use “\(folder.lastPathComponent)” so images, links and pasted images next to your document work."
        guard panel.runModal() == .OK, let chosen = panel.url else { return false }
        remember(chosen)
        return Self.canRead(folder)
    }
}
#endif
