import UIKit

/// The share extension's principal class (`NSExtensionPrincipalClass`):
/// Save to Bible from another app's share sheet, in a navigation
/// controller of its own so the screen has the standard bar.
final class ShareViewController: UINavigationController {
    override func viewDidLoad() {
        super.viewDidLoad()
        guard viewControllers.isEmpty else { return }
        let save = BibleShareViewController { [weak self] in self?.extensionContext }
        setViewControllers([save], animated: false)
    }
}
