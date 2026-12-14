#if canImport(UIKit)
import HappyCore
import HappyLayout
import ImageIO
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// Settings › Appearance › Chat Wallpaper: every wallpaper as a preview of
/// a chat's ground, as Telegram lists its chat backgrounds, the phone's
/// choice ticked. A pattern is chosen with a tap; Your picture opens the
/// system's photo picker (no photo library permission), again whenever it
/// is tapped. Chosen here, a wallpaper is this phone's newest choice
/// (`ChatWallpapers`), sync on or off. desktop's picker has the same
/// wallpapers in the same order under the same names.
final class ChatWallpaperViewController: UIViewController, PHPickerViewControllerDelegate {
    private static let choices: [ChatWallpaperChoice.Wallpaper] = [.none] + ChatWallpaperChoice.Wallpaper.patterns + [.custom]

    private let scroll = UIScrollView()
    private var swatches: [ChatWallpaperSwatch] = []
    private var watch: Watch?

    init() {
        super.init(nibName: nil, bundle: nil)
        title = Strings.ChatWallpaper.picker
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(Palette.settingsGround)
        view.accessibilityIdentifier = "chat-wallpaper"
        navigationItem.largeTitleDisplayMode = .never
        scroll.alwaysBounceVertical = true
        view.addSubview(scroll)
        for wallpaper in Self.choices {
            let swatch = ChatWallpaperSwatch(wallpaper: wallpaper)
            swatch.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
            scroll.addSubview(swatch)
            swatches.append(swatch)
        }
        watch = ChatWallpapers.shared.watch { [weak self] in self?.apply() }
        ChatWallpapers.shared.readTiles()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.frame = view.bounds
        let width = scroll.readableColumn(width: view.bounds.width)
        let layout = ChatWallpaperPickerLayout(width: width, count: swatches.count)
        for (swatch, choice) in zip(swatches, layout.choices) { swatch.place(choice) }
        scroll.contentSize = CGSize(width: width, height: layout.contentHeight)
    }

    /// Each preview as its wallpaper paints a chat, and the phone's choice ticked.
    private func apply() {
        let wallpapers = ChatWallpapers.shared
        let chosen = wallpapers.activeWallpaper
        for swatch in swatches {
            switch swatch.wallpaper {
            case .none:
                swatch.shown = .none
            case .custom:
                // The phone's own picture while it is the choice; otherwise
                // a picture is still to be picked.
                if chosen == .custom, case .picture = wallpapers.shown { swatch.shown = wallpapers.shown } else { swatch.shown = .none }
            case .braces, .tags, .prompt, .lambda:
                swatch.shown = wallpapers.tiles[swatch.wallpaper].map { .pattern(swatch.wallpaper, $0) } ?? .none
            }
            swatch.isChosen = swatch.wallpaper == chosen
        }
    }

    @objc private func tapped(_ swatch: ChatWallpaperSwatch) {
        choose(swatch.wallpaper)
    }

    /// A tap on `wallpaper`'s preview.
    private func choose(_ wallpaper: ChatWallpaperChoice.Wallpaper) {
        guard wallpaper == .custom else { return ChatWallpapers.shared.choose(wallpaper) }
        guard presentedViewController == nil else { return }
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
    }

    nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        let item = results.first.map { WallpaperPhoto(provider: $0.itemProvider) }
        MainActor.assumeIsolated {
            let loading = item.map { item in Task { await Self.load(item) } }
            picker.dismiss(animated: true) { [weak self] in
                guard let self, let loading else { return }
                Task { [weak self] in
                    guard let image = await loading.value else {
                        guard let self, self.view.window != nil else { return }
                        Alerts.show(Strings.ChatWallpaper.pictureFailed, on: self)
                        return
                    }
                    self?.picked(image)
                }
            }
        }
    }

    /// The person's picture becomes the phone's choice.
    func picked(_ image: UIImage) {
        Task { [weak self] in
            do {
                try await ChatWallpapers.shared.choosePicture(image)
            } catch {
                guard let self, view.window != nil else { return }
                Alerts.show(Strings.ChatWallpaper.pictureFailed, on: self)
            }
        }
    }

    /// The picker's file only lives inside its callback, so it is decoded
    /// there, upright and at most 2048 on its longest edge, off the main
    /// thread.
    private nonisolated static func load(_ item: WallpaperPhoto) async -> UIImage? {
        await withCheckedContinuation { continuation in
            _ = item.provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { @Sendable url, _ in
                guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return continuation.resume(returning: nil) }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2048,
                ]
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return continuation.resume(returning: nil) }
                continuation.resume(returning: UIImage(cgImage: image))
            }
        }
    }
}

/// The picker's item. NSItemProvider is safe to hand across threads (its
/// loads call back on their own queues), but this SDK doesn't mark it
/// Sendable.
private struct WallpaperPhoto: @unchecked Sendable {
    let provider: NSItemProvider
}

/// One wallpaper on the picker: a small chat's ground over the surface
/// (desktop's swatch: the tile at a quarter of its size, laid twice so its
/// faint ink shows), its name under it, and, while it is the phone's
/// choice, an accent ring inside its edge and a check in its corner.
final class ChatWallpaperSwatch: UIControl {
    let wallpaper: ChatWallpaperChoice.Wallpaper

    var shown: ChatWallpapers.Shown {
        get { ground.shown }
        set {
            ground.shown = newValue
            // Your picture, before one is picked, says what it is for.
            glyph.isHidden = wallpaper != .custom || newValue != .none
        }
    }

    var isChosen = false {
        didSet {
            guard isChosen != oldValue else { return }
            apply()
        }
    }

    private let preview = UIView()
    private let ground = ChatWallpaperView(tile: ChatWallpaperPickerLayout.Metrics.previewTile, coats: 2)
    private let ring = UIView()
    private let checkBack = UIView()
    private let check = IconView(.ionicons("checkmark-circle"), size: ChatWallpaperPickerLayout.Metrics.check, tint: Palette.radioActive)
    private let glyph = IconView(.ionicons("image-outline"), size: ChatWallpaperPickerLayout.Metrics.glyph, tint: Palette.textSecondary)
    private let label = UILabel()

    init(wallpaper: ChatWallpaperChoice.Wallpaper) {
        self.wallpaper = wallpaper
        super.init(frame: .zero)
        preview.isUserInteractionEnabled = false
        preview.backgroundColor = UIColor(Palette.surface)
        preview.layer.cornerRadius = ChatWallpaperPickerLayout.Metrics.radius
        preview.layer.cornerCurve = .continuous
        preview.clipsToBounds = true
        ring.isUserInteractionEnabled = false
        ring.layer.cornerRadius = ChatWallpaperPickerLayout.Metrics.radius
        ring.layer.cornerCurve = .continuous
        checkBack.isUserInteractionEnabled = false
        checkBack.backgroundColor = UIColor(Palette.surface)
        checkBack.layer.cornerRadius = ChatWallpaperPickerLayout.Metrics.check / 2
        label.font = Fonts.ui(.medium, size: 13)
        label.textAlignment = .center
        label.text = Strings.ChatWallpaper.name(wallpaper)
        addSubview(preview)
        preview.addSubview(ground)
        preview.addSubview(glyph)
        preview.addSubview(checkBack)
        preview.addSubview(check)
        preview.addSubview(ring)
        addSubview(label)
        isAccessibilityElement = true
        accessibilityLabel = label.text
        accessibilityIdentifier = "wallpaper-\(wallpaper.rawValue)"
        glyph.isHidden = wallpaper != .custom
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in self.apply() }
        apply()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func place(_ choice: ChatWallpaperPickerLayout.Choice) {
        frame = choice.frame
        preview.frame = choice.preview
        ground.frame = preview.bounds
        ring.frame = preview.bounds
        label.frame = choice.label
        checkBack.frame = choice.check
        check.frame = choice.check
        glyph.frame = choice.glyph
    }

    override var isHighlighted: Bool {
        didSet { preview.alpha = isHighlighted ? 0.7 : 1 }
    }

    private func apply() {
        // Inside its own edge, so the choice moving moves nothing.
        ring.layer.borderWidth = isChosen ? ChatWallpaperPickerLayout.Metrics.ring : 1
        ring.layer.borderColor = UIColor(isChosen ? Palette.radioActive : Palette.divider).resolvedColor(with: traitCollection).cgColor
        check.isHidden = !isChosen
        checkBack.isHidden = !isChosen
        label.textColor = UIColor(isChosen ? Palette.settingsText : Palette.settingsSecondary)
        accessibilityTraits = isChosen ? [.button, .selected] : .button
    }
}
#endif
