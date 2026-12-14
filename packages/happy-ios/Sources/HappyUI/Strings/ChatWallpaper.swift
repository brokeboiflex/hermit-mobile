import Foundation
import HappyCore

extension Strings {
    /// Settings › Appearance › Chat Wallpaper and Sync wallpaper
    /// (`ChatWallpapers`). Not in happy-app's catalogs: every language's are
    /// in `TranslationCatalog.nativeSources` (`chatWallpaperSources`). The
    /// wallpapers' names are desktop's picker's (`ChatWallpaperPicker`).
    enum ChatWallpaper {
        static var title: String { localized("native.chatWallpaper.title", "Sync wallpaper") }
        static var description: String {
            localized("native.chatWallpaper.description", "Use the same wallpaper as your computers. Off, this phone keeps its own.")
        }
        static var picker: String { localized("native.chatWallpaper.picker", "Chat Wallpaper") }
        static var pictureFailed: String { localized("native.chatWallpaper.pictureFailed", "This picture can’t be used as the wallpaper.") }

        static func name(_ wallpaper: ChatWallpaperChoice.Wallpaper) -> String {
            switch wallpaper {
            case .none: localized("native.chatWallpaper.none", "None")
            case .braces: localized("native.chatWallpaper.braces", "Braces")
            case .tags: localized("native.chatWallpaper.tags", "Tags")
            case .prompt: localized("native.chatWallpaper.prompt", "Prompt")
            case .lambda: localized("native.chatWallpaper.lambda", "Lambda")
            case .custom: localized("native.chatWallpaper.custom", "Your picture")
            }
        }
    }
}
