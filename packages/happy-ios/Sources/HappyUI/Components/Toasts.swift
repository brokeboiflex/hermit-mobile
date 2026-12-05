#if canImport(UIKit)
import UIKit

/// A screen whose own controls sit under its safe area's top (a viewer
/// with no bar): the insets a toast is placed under instead.
@MainActor
protocol ToastPlacing: AnyObject {
    var toastInsets: UIEdgeInsets { get }
}

/// A toast (`WarningToastView`) over a screen that keeps none of its own,
/// for what finishes after the person has moved on from the act (a Save to
/// Bible from a message's menu, a share sheet or a file's preview). It
/// lies over the screen under its bar and moves nothing; only its card
/// takes touches. A warning stays until it is closed or the screen goes,
/// as every warning toast does; a confirmation goes by itself after
/// `confirmationTime`, and is closed early by its button.
@MainActor
enum Toasts {
    static let confirmationTime: Duration = .seconds(4)

    /// Says `text` over `host`'s view, replacing what a toast there said.
    static func show(_ text: String, tone: WarningToastView.Tone, on host: UIViewController) {
        guard let view = host.viewIfLoaded else { return }
        let overlay = view.subviews.lazy.compactMap { $0 as? ToastOverlay }.first ?? {
            let made = ToastOverlay(frame: view.bounds)
            view.addSubview(made)
            return made
        }()
        overlay.placing = host as? ToastPlacing
        view.bringSubviewToFront(overlay)
        overlay.show(text, tone: tone)
    }
}

/// Fills its screen's view, the toast placed in it from that view's bounds
/// and safe area (`WarningToastLayout`).
final class ToastOverlay: UIView {
    let toast = WarningToastView()
    weak var placing: ToastPlacing?
    private var hiding: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(toast)
        toast.onClose = { [weak self] in self?.hiding?.cancel() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        toast.place(in: bounds, safeArea: placing?.toastInsets ?? safeAreaInsets)
    }

    /// Only the card is touched; the screen takes every other touch.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        toast.point(inside: convert(point, to: toast), with: event)
    }

    func show(_ text: String, tone: WarningToastView.Tone) {
        hiding?.cancel()
        toast.tone = tone
        setNeedsLayout()
        toast.show(text)
        guard tone == .confirmation else { return }
        hiding = Task { [weak self] in
            try? await Task.sleep(for: Toasts.confirmationTime)
            guard !Task.isCancelled else { return }
            self?.toast.hide()
        }
    }
}
#endif
