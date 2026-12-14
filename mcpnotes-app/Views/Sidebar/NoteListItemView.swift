import SwiftUI

/// A single row in the sidebar note list, shared by macOS and iOS.
///
/// Rendered by ``SidebarView`` for every list mode (all notes, by tag, favorites) and for search
/// results. It only ever needs a ``NoteMetadata`` — never a note's full body — in line with the
/// app's lazy note loading: the body preview comes from ``NoteMetadata/preview`` and search
/// snippets are precomputed by ``NoteStore/searchNoteBodies(query:in:)`` via ``SnippetBuilder``.
///
/// Layout, top to bottom:
/// 1. Filename (headline, one line), optionally followed by a semantic-similarity percentage
///    and an orange bookmark icon.
/// 2. Modification date plus as many tag capsules as fit horizontally (`ViewThatFits` tries all
///    tags first, then progressively fewer with a trailing "…").
/// 3. Either the bolded search snippet (up to two lines) or the plain body preview (one line).
struct NoteListItemView: View {
    /// The note to display. Metadata only; the row never loads the note body.
    let note: NoteMetadata
    /// Semantic similarity in `0...1` for "Related" (RAG) search results, shown as a percentage
    /// next to the title. `nil` hides it. Only populated on macOS — RAG never activates on iOS.
    var score: Float? = nil
    /// The current search text. Passed by ``SidebarView`` for Title/Content results but currently
    /// unused by the row itself (highlighting is driven by ``searchSnippet``).
    var searchQuery: String? = nil
    /// Precomputed context around a body match (Content search results). When non-`nil` it
    /// replaces the body preview, with ``SnippetBuilder/Match/match`` rendered in bold.
    var searchSnippet: SnippetBuilder.Match? = nil
    /// Whether the row should draw itself in "selected" colors (white text/icons on the accent
    /// background that ``SidebarView`` paints). ``SidebarView`` only ever sets this on iOS, where
    /// the native inset-list selection is a dull gray; on macOS it is always `false` and the
    /// native accent-colored list selection is used instead.
    var isSelected: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(note.filename)
                    .font(.headline)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                if score != nil || note.isBookmarked {
                    Spacer(minLength: 4)
                }
                if let score {
                    Text(String(format: "%.0f%%", score * 100))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
                if note.isBookmarked {
                    Image(systemName: "bookmark.fill")
                        .font(.caption)
                        .foregroundStyle(isSelected ? Color.white : Color.orange)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(formattedDate)
                    .font(.caption)
                    .lineLimit(1)
                    .fixedSize()
                if !note.tags.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        tagsRow(count: note.tags.count, truncated: false)
                        ForEach(Array(stride(from: note.tags.count - 1, through: 0, by: -1)), id: \.self) { count in
                            tagsRow(count: count, truncated: true)
                        }
                    }
                }
            }

            if let searchSnippet {
                Text(attributedSnippet(searchSnippet))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else if !note.preview.isEmpty {
                Text(note.preview)
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.5))
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 6)
        .foregroundStyle(isSelected ? .white : .primary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityDescription)
    }

    /// One candidate layout for the tag line inside the row's `ViewThatFits`.
    /// - Parameters:
    ///   - count: Number of leading tags from ``NoteMetadata/tags`` to show.
    ///   - truncated: Appends a "…" marker when some tags were dropped.
    /// - Returns: A horizontal stack of tag capsules.
    private func tagsRow(count: Int, truncated: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(note.tags.prefix(count), id: \.self) { tag in
                tagCapsule(tag)
            }
            if truncated {
                Text("…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// A single tag rendered as a caption-sized label on a translucent capsule.
    private func tagCapsule(_ tag: String) -> some View {
        Text(tag)
            .font(.caption)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.secondary.opacity(0.2), in: Capsule())
    }

    /// Builds the search-result snippet text with the matched substring emphasized.
    /// - Parameter snippet: Context before/after and the match itself, from ``SnippetBuilder``.
    /// - Returns: `before + match + after`, where `match` is bold subheadline in the primary
    ///   color (white when ``isSelected``).
    private func attributedSnippet(_ snippet: SnippetBuilder.Match) -> AttributedString {
        var result = AttributedString(snippet.before)
        var highlighted = AttributedString(snippet.match)
        highlighted.font = Font.subheadline.bold()
        highlighted.foregroundColor = isSelected ? Color.white : Color.primary
        result += highlighted
        result += AttributedString(snippet.after)
        return result
    }

    /// The note's modification date in long date style, without time.
    private var formattedDate: String {
        note.modifiedAt.formatted(date: .long, time: .omitted)
    }

    /// VoiceOver label for the combined row: filename, then tags (if any), then "Favorite" when
    /// bookmarked.
    private var accessibilityDescription: String {
        let base = note.tags.isEmpty
            ? note.filename
            : String(localized: "\(note.filename), tags: \(note.tags.joined(separator: ", "))")
        return note.isBookmarked ? "\(base), \(String(localized: "Favorite"))" : base
    }
}
