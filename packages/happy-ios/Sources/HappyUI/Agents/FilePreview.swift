#if canImport(UIKit)
import HappyCore
import HappyLayout
import QuickLook
import UIKit

/// A document or file a tool presented, shown in Quick Look: its bytes are
/// read through the paired computer into a folder of its own in the caches,
/// under the name it was presented with, previewed from there, and removed
/// when the preview closes. Quick Look draws the file under the app's own
/// bar (`FilePreviewViewController`), whose share sheet adds the app's own
/// actions (`activities`: Save to Bible) to the system's.
@MainActor
final class FilePreview: NSObject {
    private let loader: MediaLoader
    private let media: Media
    private let folder = FilePreview.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    /// The app's own actions the share sheet offers, made for the screen
    /// they act from.
    var activities: (UIViewController) -> [UIActivity] = { _ in [] }

    private static var cleared = false

    /// Where previews are read to; what a preview left (the app ended while
    /// one showed) goes at the next launch's first preview. Not when a
    /// computer is forgotten: the folders aren't filed by computer, and
    /// clearing them all would pull the file from under another computer's
    /// open preview.
    static let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Agents/files", isDirectory: true)

    init(loader: MediaLoader, media: Media) {
        self.loader = loader
        self.media = media
    }

    /// The preview, in a navigation controller of its own to present; nil
    /// when the bytes could not be read.
    func controller() async -> UIViewController? {
        if !Self.cleared {
            Self.cleared = true
            let root = Self.root
            await Task.detached(priority: .userInitiated) { try? FileManager.default.removeItem(at: root) }.value
        }
        let name = (media.item.name as NSString).lastPathComponent
        let url = folder.appendingPathComponent(name.isEmpty ? "file" : name)
        guard await loader.download(media, to: url) else { return nil }
        let preview = FilePreviewViewController(url: url, activities: activities)
        let folder = folder
        preview.onClose = { Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) } }
        let navigation = UINavigationController(rootViewController: preview)
        navigation.modalPresentationStyle = .fullScreen
        return navigation
    }
}

/// One file in Quick Look, under a standard navigation bar: Done, its
/// name, and Share, whose sheet has the system's actions and the app's
/// (`activities`).
@MainActor
final class FilePreviewViewController: UIViewController, QLPreviewControllerDataSource {
    private let url: URL
    private let activities: (UIViewController) -> [UIActivity]
    private let quickLook = QLPreviewController()
    /// Once it is gone: its file can go.
    var onClose: (() -> Void)?

    private lazy var shareItem: UIBarButtonItem = {
        let item = UIBarButtonItem(image: .icon(.ionicons("share-outline"), size: 22), primaryAction: UIAction { [weak self] _ in self?.share() })
        item.accessibilityLabel = Strings.ArtifactMedia.share
        item.accessibilityIdentifier = "file-preview-share"
        return item
    }()

    init(url: URL, activities: @escaping (UIViewController) -> [UIActivity]) {
        self.url = url
        self.activities = activities
        super.init(nibName: nil, bundle: nil)
        title = url.lastPathComponent
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(Palette.surface)
        view.accessibilityIdentifier = "file-preview"
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        navigationItem.leftBarButtonItem?.accessibilityIdentifier = "file-preview-done"
        navigationItem.rightBarButtonItem = shareItem
        quickLook.dataSource = self
        addChild(quickLook)
        view.addSubview(quickLook.view)
        quickLook.didMove(toParent: self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        quickLook.view.frame = view.bounds
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if navigationController?.isBeingDismissed == true || isBeingDismissed {
            onClose?()
            onClose = nil
        }
    }

    private func share() {
        guard presentedViewController == nil else { return }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: activities(self))
        sheet.popoverPresentationController?.barButtonItem = shareItem
        present(sheet, animated: true)
    }

    nonisolated func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

    nonisolated func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
        MainActor.assumeIsolated { url as NSURL }
    }
}
#endif
