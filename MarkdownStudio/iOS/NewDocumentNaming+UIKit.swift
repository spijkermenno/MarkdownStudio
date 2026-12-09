#if os(iOS)
import UIKit

/// Creates new documents under a timestamp instead of "Untitled".
///
/// SwiftUI writes every new document to a temporary "Untitled.md" that the
/// document browser then moves into place. Renaming that file first means a
/// document never exists as "Untitled", and never lands on a path another
/// document just left: the system's document service matches such a path to
/// its stale Recents entry and fails ("Unable to Import Document").
///
/// It sits between the launch screen's document browser and SwiftUI's
/// delegate, renames in the import handler and forwards everything else. If
/// the browser isn't found, documents start as "Untitled" and are renamed
/// once open.
final class NewDocumentNaming: NSObject, UIDocumentBrowserViewControllerDelegate {
    // Set once; the forwarding overrides below read it from any thread.
    private nonisolated(unsafe) let original: any UIDocumentBrowserViewControllerDelegate

    private init(original: any UIDocumentBrowserViewControllerDelegate) {
        self.original = original
    }

    /// Wraps the delegate of each scene's launch browser (again if SwiftUI replaced it).
    static func install() {
        for controller in documentControllers() {
            let browser = controller.launchOptions.browserViewController
            guard let delegate = browser.delegate, !(delegate is NewDocumentNaming) else { continue }
            let naming = NewDocumentNaming(original: delegate)
            browser.delegate = naming
            // The browser holds its delegate weakly.
            objc_setAssociatedObject(browser, &associationKey, naming, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
    }

    private nonisolated(unsafe) static var associationKey = 0

    private static func documentControllers() -> [UIDocumentViewController] {
        func find(in controller: UIViewController) -> [UIDocumentViewController] {
            let own = (controller as? UIDocumentViewController).map { [$0] } ?? []
            return own + controller.children.flatMap { find(in: $0) }
        }
        return UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .compactMap(\.rootViewController)
            .flatMap { find(in: $0) }
    }

    func documentBrowser(_ controller: UIDocumentBrowserViewController,
                         didRequestDocumentCreationWithHandler importHandler: @escaping (URL?, UIDocumentBrowserViewController.ImportMode) -> Void) {
        guard let create = original.documentBrowser(_:didRequestDocumentCreationWithHandler:) else {
            importHandler(nil, .none)
            return
        }
        create(controller) { url, mode in
            importHandler(url.map(Self.timestamped) ?? url, mode)
        }
    }

    /// The new document's temporary file, moved to a folder of its own under
    /// a timestamp. SwiftUI calls the import handler off the main thread.
    nonisolated private static func timestamped(_ url: URL) -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("NewDocument", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let renamed = folder.appendingPathComponent(DocumentName.timestamped())
            .appendingPathExtension(url.pathExtension.isEmpty ? "md" : url.pathExtension)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: renamed)
            return renamed
        } catch {
            return url
        }
    }

    // Everything else goes to SwiftUI's delegate.

    nonisolated override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || original.responds(to: selector)
    }

    nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
        original.responds(to: selector) ? original : super.forwardingTarget(for: selector)
    }
}
#endif
