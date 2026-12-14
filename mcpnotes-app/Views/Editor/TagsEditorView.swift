import SwiftUI

/// Edits a note's tags as removable capsules followed by an "Add tag…" input with prefix
/// autocomplete.
///
/// The second row of ``FrontmatterView`` (hosted as a scrolling header inside the note's text view).
/// Shared by macOS and iOS, with `#if os()` branches only for the suggestions presentation:
/// - **macOS:** a floating overlay dropdown below the field, navigable with ↑/↓ and Return, with
///   hover highlighting.
/// - **iOS:** a popover (with 44pt-minimum rows), because an overlay drawn outside the hosting
///   view's frame is not hit-testable there.
///
/// Capsules and the input are laid out by ``FlowLayout``; the input uses
/// `.flowFillsRemainingWidth(minWidth:)`, which must remain its outermost modifier.
/// Every modification of ``tags`` is followed by a call to ``onChange``.
struct TagsEditorView: View {
    /// The note's tags; modified in place on add/remove.
    @Binding var tags: [String]
    /// All tags known across notes; the source for autocomplete suggestions.
    let allTags: [String]
    /// Called after ``tags`` changed (used by the editor to schedule an autosave).
    var onChange: () -> Void

    /// Text currently typed into the "Add tag…" field.
    @State private var newTagText = ""
    /// Focus state of the input. Not used to gate suggestions — see ``showSuggestions``.
    @FocusState private var isInputFocused: Bool
    /// Index into ``suggestions`` highlighted via arrow keys or hover; `nil` when none.
    @State private var highlightedIndex: Int? = nil
    /// Measured height of the input (macOS), used to offset the overlay dropdown below it.
    @State private var textFieldHeight: CGFloat = 22
    #if os(iOS)
    /// Whether the iOS suggestions popover is shown; mirrors ``showSuggestions`` on every keystroke.
    @State private var isSuggestionsPopoverPresented = false
    #endif

    /// Tags from ``allTags`` that start with the typed text (case-insensitive) and aren't already
    /// on the note. Empty while nothing is typed.
    private var suggestions: [String] {
        let existing = Set(tags)
        let q = newTagText.lowercased()
        return allTags.filter {
            !existing.contains($0) &&
            !q.isEmpty &&
            $0.lowercased().hasPrefix(q)
        }
    }

    // Not gated on `isInputFocused`: @FocusState doesn't reliably sync here — this TextField is
    // hosted via UIHostingController inside a UITextView (the note body's own text container),
    // and that nested-first-responder setup on iOS leaves `isInputFocused` stuck at false even
    // while the field is actively receiving keystrokes. Non-empty query text is itself evidence
    // the field is in use, so it stands in as the visibility gate on both platforms.
    /// Whether the suggestions list should be visible: text is typed and at least one tag matches.
    private var showSuggestions: Bool {
        !newTagText.isEmpty && !suggestions.isEmpty
    }

    var body: some View {
        FlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(tags, id: \.self) { tag in
                tagCapsule(tag)
            }

            TextField("Add tag…", text: $newTagText)
                .textFieldStyle(.plain)
                .focused($isInputFocused)
                .onChange(of: newTagText) {
                    highlightedIndex = nil
                    #if os(iOS)
                    isSuggestionsPopoverPresented = showSuggestions
                    #endif
                }
                .onSubmit { commitNewTag() }
                .onKeyPress(.downArrow) {
                    guard !suggestions.isEmpty else { return .ignored }
                    highlightedIndex = ((highlightedIndex ?? -1) + 1) % suggestions.count
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    guard !suggestions.isEmpty else { return .ignored }
                    let count = suggestions.count
                    highlightedIndex = ((highlightedIndex ?? count) - 1 + count) % count
                    return .handled
                }
                .onKeyPress(.return) {
                    guard let idx = highlightedIndex, idx < suggestions.count else { return .ignored }
                    selectSuggestion(suggestions[idx])
                    return .handled
                }
                .accessibilityLabel("New tag name")
                #if os(macOS)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    textFieldHeight = $0
                }
                // Floating overlay: NSHostingView hit-tests SwiftUI content correctly even when
                // it renders outside the view's reported frame, so this works on macOS.
                .overlay(alignment: .topLeading) {
                    if showSuggestions {
                        suggestionsDropdown
                            .offset(y: textFieldHeight + 2)
                    }
                }
                .zIndex(10)
                #else
                // A same-tree overlay (as used on macOS) is visible on iOS but untappable: this
                // TextField lives inside a UIHostingController hosted as a subview of the note's
                // UITextView, and that hosting view only hit-tests points within its
                // Auto-Layout-reported frame — content an overlay draws outside that frame falls
                // through to the UITextView underneath (placing the text cursor) instead of
                // reaching the suggestion buttons. A popover is presented by UIKit as its own
                // layer above everything, so it hit-tests correctly and — unlike laying the list
                // out inline — doesn't grow the header and push the note body down.
                .popover(isPresented: $isSuggestionsPopoverPresented, arrowEdge: .bottom) {
                    suggestionsDropdown
                        .presentationCompactAdaptation(.popover)
                }
                #endif
                // Must stay the outermost modifier: FlowLayout reads layout values off its
                // direct subviews only.
                .flowFillsRemainingWidth(minWidth: 120)
        }
    }

    // Sized for a 44pt-minimum touch target on iOS; macOS keeps the tighter, mouse-oriented sizing.
    #if os(iOS)
    /// Minimum height of a suggestion row (44pt touch target).
    private let rowMinHeight: CGFloat = 44
    /// Horizontal padding of a suggestion row.
    private let rowHorizontalPadding: CGFloat = 14
    /// Minimum width of the suggestions list.
    private let dropdownMinWidth: CGFloat = 220
    /// Font of a suggestion row.
    private let rowFont: Font = .body
    #else
    /// Minimum height of a suggestion row.
    private let rowMinHeight: CGFloat = 20
    /// Horizontal padding of a suggestion row.
    private let rowHorizontalPadding: CGFloat = 10
    /// Minimum width of the suggestions list.
    private let dropdownMinWidth: CGFloat = 150
    /// Font of a suggestion row.
    private let rowFont: Font = .callout
    #endif

    /// The list of suggestion buttons, shared by the macOS overlay and the iOS popover. Tapping a
    /// row adds that tag; the highlighted row is tinted.
    private var suggestionsDropdown: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.element) { index, suggestion in
                Button {
                    selectSuggestion(suggestion)
                } label: {
                    Text(suggestion)
                        .font(rowFont)
                        .frame(maxWidth: .infinity, minHeight: rowMinHeight, alignment: .leading)
                        .padding(.horizontal, rowHorizontalPadding)
                        .contentShape(Rectangle())
                        .background(
                            highlightedIndex == index ? Color.accentColor.opacity(0.15) : Color.clear
                        )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering { highlightedIndex = index }
                }
            }
        }
        .frame(minWidth: dropdownMinWidth)
        .padding(.vertical, 4)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(.separator, lineWidth: 0.5)
        }
    }

    /// A capsule showing one tag (single line, truncating) with a remove button.
    /// - Parameter tag: The tag to display.
    /// - Returns: The capsule view.
    private func tagCapsule(_ tag: String) -> some View {
        HStack(spacing: 3) {
            // A single tag wider than the whole row truncates instead of wrapping mid-word.
            Text(tag)
                .lineLimit(1)
            Button {
                removeTag(tag)
            } label: {
                Image(systemName: "xmark")
                    .imageScale(.small)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove tag \(tag)")
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(.secondary.opacity(0.15), in: Capsule())
    }

    /// Adds the chosen suggestion, clears the input and highlight, and dismisses the iOS popover.
    /// - Parameter suggestion: The tag to add.
    private func selectSuggestion(_ suggestion: String) {
        addTag(suggestion)
        newTagText = ""
        highlightedIndex = nil
        #if os(iOS)
        isSuggestionsPopoverPresented = false
        #endif
    }

    /// Appends a whitespace-trimmed tag and calls ``onChange``. Ignores empty input and exact
    /// duplicates.
    /// - Parameter tag: The raw tag text.
    private func addTag(_ tag: String) {
        let trimmed = tag.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !tags.contains(trimmed) else { return }
        tags.append(trimmed)
        onChange()
    }

    /// Adds the typed text as a tag (on submit) and clears the input.
    private func commitNewTag() {
        addTag(newTagText)
        newTagText = ""
    }

    /// Removes every occurrence of `tag` from ``tags`` and calls ``onChange``.
    /// - Parameter tag: The tag to remove.
    private func removeTag(_ tag: String) {
        tags.removeAll { $0 == tag }
        onChange()
    }
}
