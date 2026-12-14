import SwiftUI

/// Display mode of the notes sidebar list.
///
/// Selected via a toolbar `Menu` in `SidebarView` and shared by macOS and iOS. Search is
/// deliberately **not** a mode: it's `.searchable(text:)` state layered on top, and whenever the
/// search text is non-empty the sidebar shows Title/Content/Related results instead of the
/// selected mode's content (switching modes resets the search). The `Int` raw value makes the
/// mode easy to persist (e.g. in `@AppStorage`).
public enum SidebarMode: Int, CaseIterable, Hashable {
    /// Every note in a flat list.
    case all
    /// Notes grouped under each of their tags.
    case byTag
    /// Only bookmarked notes (``NoteMetadata/isBookmarked``).
    case favorites

    /// SF Symbol name used for the mode's menu item / toolbar icon.
    public var symbolName: String {
        switch self {
        case .all:       "text.page"
        case .byTag:     "tag"
        case .favorites: "bookmark"
        }
    }

    /// Localized label shown in the mode-picker menu.
    public var label: LocalizedStringKey {
        switch self {
        case .all:       "All Notes"
        case .byTag:     "By Tags"
        case .favorites: "Favorites"
        }
    }

    /// Localized navigation title shown above the sidebar list while this mode is active.
    public var navigationTitle: LocalizedStringKey {
        switch self {
        case .all:       "Notes"
        case .byTag:     "Tags"
        case .favorites: "Favorite"
        }
    }
}
