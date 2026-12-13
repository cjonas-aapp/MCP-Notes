# Editor

← [Documentation index](README.md)

## Features

- **Syntax highlighting** for CommonMark + GFM (`MarkdownHighlighter`, cross-platform).
- **Header with frontmatter:** file name (rename), tags, uid. `FrontmatterView` sits *inside* the text view and scrolls with the note body.
- **Rename in place:** edit the file name in the header. On macOS, Enter applies and Escape cancels; on iOS, use Cancel/Apply. Wikilinks in other notes are updated automatically.
- **Tags:** shown as capsules that wrap to new lines (`FlowLayout`).
- **Wikilinks:** `[[Note Name]]`. Click or tap to open, insert with the picker (`WikilinkPickerView`). Regular links `[text](url)` open too.
- **Lists:** Enter continues a list, and numbered lists renumber themselves.
- **Formatting toolbar:** bold, italic, strikethrough, code, bullet list, numbered list, insert link. It works on the selection, even across several lines (`TextFormatProxy`).
- **Images:** pasting an image saves it next to the notes and inserts `![[filename]]`, which is shown inline as a preview.
- **Code blocks:** shaded background and a copy button.
- **Autosave:** 1 s after the last keystroke (`EditorViewModel`).
- **Back/forward navigation** between notes, like a browser.
- **Bookmark, share, delete** from the editor toolbar. On macOS, a note can also open in its own window.

## Structure

```
NoteEditorView                    loads the full note in .task(id:), owns EditorViewModel
└── MarkdownEditorView
    └── MarkdownTextViewRepresentable
        ├── +macOS.swift          NSTextView (TextKit 2)
        └── +iOS.swift            UITextView
            └── FrontmatterView   hosted as a subview at the top of the document
```

Both representables share the same name and parameters, so `MarkdownEditorView` doesn't need to know the platform. Only one of the two files is compiled on each platform (see [Platforms](platforms.md#platform-filtering)).

When you switch notes, the whole editor view is rebuilt (`.id(note.id)`). That releases the old note's body automatically.

## macOS scrolling rules (TextKit 2)

Long notes caused several scroll bugs on macOS. Their fixes must stay in place:

- **Full layout on open/resize:** `ensureFullLayout()` lays out all text once so the scroll bar knows the real document height. It runs from `layout()` only when the width changes, and is deferred with `DispatchQueue.main.async`.
- **Height floor:** `setFrameSize(_:)` never shrinks below `fullDocumentHeight`, because TextKit 2 later underestimates the height and the scroll bar would jump.
- **Draw only what's visible:** `drawBackground(in:)` paints code-block backgrounds only inside the visible range. Looping over all code blocks caused high CPU while scrolling.
- **Tracking areas:** `updateTrackingAreas()` must remove the old tracking area before adding a new one. AppKit calls it on every scroll.
