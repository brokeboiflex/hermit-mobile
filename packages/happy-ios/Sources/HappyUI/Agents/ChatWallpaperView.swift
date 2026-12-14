#if canImport(UIKit)
import HappyCore
import HappyLayout
import UIKit

/// An agent's chat's ground under the transcript and the composer, as
/// desktop paints its conversation (`styles/chat-wallpaper.css`): over the
/// screen's surface, a pattern's tile repeated from the top-left corner, or
/// the person's picture covering it, centred, under a veil of the surface
/// at 82%. It holds still while the transcript scrolls over it, and follows
/// light and dark with the surface. The picker's previews are the same
/// ground at a smaller tile (`ChatWallpaperPickerLayout`).
final class ChatWallpaperView: UIView {
    var shown = ChatWallpapers.Shown.none {
        didSet {
            guard shown != oldValue else { return }
            apply()
        }
    }

    /// The pattern's side, and how many times it is laid: a preview lays its
    /// smaller tile twice, as desktop's swatch does, or its faint ink would
    /// vanish.
    private let tile: CGFloat
    private let coats: Int
    private var tiles: [CALayer] = []
    private let picture = UIImageView()
    private let veil = UIView()

    init(tile: CGFloat = ChatWallpaperLayout.Metrics.tile, coats: Int = 1) {
        self.tile = tile
        self.coats = max(1, coats)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        // The surface at 82% in the appearance shown, light or dark.
        veil.backgroundColor = UIColor { traits in
            UIColor(Palette.surface).resolvedColor(with: traits).withAlphaComponent(ChatWallpaperLayout.Metrics.veilOpacity)
        }
        addSubview(picture)
        addSubview(veil)
        apply()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        picture.frame = bounds
        veil.frame = bounds
        placeTiles()
    }

    private func apply() {
        if case .picture(let image) = shown {
            picture.image = image
        } else {
            picture.image = nil
        }
        picture.isHidden = picture.image == nil
        veil.isHidden = picture.isHidden
        placeTiles()
    }

    /// One layer per tile and coat, sharing the decoded image: composited,
    /// never drawn, and laid out again only when the size changes.
    private func placeTiles() {
        guard case .pattern(_, let image) = shown else {
            for tile in tiles { tile.removeFromSuperlayer() }
            tiles = []
            return
        }
        let frames = Array(repeating: ChatWallpaperLayout(size: bounds.size, tile: tile).tiles, count: coats).joined()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        while tiles.count > frames.count { tiles.removeLast().removeFromSuperlayer() }
        while tiles.count < frames.count {
            let tile = CALayer()
            tile.contentsGravity = .resize
            layer.addSublayer(tile)
            tiles.append(tile)
        }
        for (tile, frame) in zip(tiles, frames) {
            tile.frame = frame
            tile.contents = image.cgImage
        }
        CATransaction.commit()
    }
}
#endif
