# Markdown Editor

The TextKit 2 editor on both platforms: highlighting, the embedded frontmatter header, formatting, and the scrolling invariants that must not regress.

## Overview

``NoteEditorView`` → ``MarkdownEditorView`` → ``MarkdownTextViewRepresentable``. The representable has **two independent implementations** with the same struct name and interface, compiled into mutually exclusive platform builds:

| File | Platform | Backing view |
| --- | --- | --- |
| `MarkdownTextViewRepresentable+macOS.swift` | macOS | `NSTextView` subclass `MarkdownTextView` |
| `MarkdownTextViewRepresentable+iOS.swift` | iOS / iPadOS | `UITextView` subclass `MarkdownTextView` |

Both offer the same features: syntax highlighting, wikilink and link tap navigation, list auto-continuation and renumbering, toolbar formatting, pasted-image insertion (`![[filename]]`), inline image-embed previews, and a copy button on code blocks. When you change one platform's editor, check whether the other needs the same change.

### Highlighting

``MarkdownHighlighter`` is cross-platform. It uses AppKit/UIKit typealiases (`PlatformFont`, `PlatformColor`) and a `UIColor` extension that mirrors AppKit's semantic color names. It tokenizes with ``MarkdownToken`` / ``MarkdownPatterns`` (CommonMark + GFM) and applies fonts and colors to the text storage. It never changes the string itself.

### Toolbar formatting

``TextFormatProxy`` holds closures that the active platform text view registers. ``NoteEditorView`` calls ``TextFormatProxy/applyWrap(_:_:)``, ``TextFormatProxy/applyPrefix(_:)``, ``TextFormatProxy/applyCode()`` and ``TextFormatProxy/insertText(_:)`` without knowing about `NSTextView` or `UITextView`. List continuation on Enter is computed by ``MarkdownListContinuation``.

### The frontmatter header

``FrontmatterView`` (filename, tags, read-only uid) is hosted **inside** the text view's document, so it scrolls with the body:

- **macOS**: an `NSHostingView` pinned to the top of the text view. Its height is reserved with an exclusion path on the text container and updated from frame-change notifications.
- **iOS**: a `UIHostingController` added with `addChild`. Its height is reserved with `textContainerInset.top`, because exclusion paths broke TextKit 2 viewport layout on long notes.

``FilenameEditorView`` is platform-split in the same way as the representable. On macOS, Enter applies the rename and Escape or losing focus reverts it. On iOS there are 44 pt Cancel and Apply buttons, and the whole name is selected on focus. ``TagsEditorView`` lays out tag capsules with ``FlowLayout``.

> Important: The `flowFillsRemainingWidth(minWidth:)` modifier must be the **outermost** modifier on its subview, because `Layout` only reads layout values from its direct subviews.

### macOS scrolling invariants (TextKit 2)

The macOS `MarkdownTextView` is TextKit 2 only. Long notes exposed several scroll bugs. Their fixes are load-bearing:

1. **Full layout once per width change.** `ensureFullLayout()` enumerates every layout fragment with `.ensuresLayout`, so that `usageBoundsForTextContainer` (which sizes the scroller thumb) is the real document height, then sets the frame directly. `sizeToFit()` does nothing without a legacy `NSLayoutManager`. It is triggered from `layout()` only when `bounds.width` changes, and is deferred with `DispatchQueue.main.async`; running it synchronously can lock in a one-line width.
2. **Height floor.** TextKit 2 later re-estimates the height from the viewport only, and `NSTextView` would shrink. `setFrameSize(_:)` clamps to `fullDocumentHeight` (which only grows) and to `minFrameHeight` (so the last inline image preview isn't clipped).
3. **Viewport-scoped drawing.** `drawBackground(in:)` paints code-block backgrounds only for fragments inside the viewport range. Never loop over, or force layout of, every code block on each redraw; doing so caused high CPU use while scrolling.
4. **Tracking areas.** `updateTrackingAreas()` must remove the previous tracking area before adding a new one. AppKit calls it on every scroll, and accumulating areas caused progressively worse freezes.

### Editor lifecycle

``ContentView`` gives ``NoteEditorView`` the identity `.id(note.id)`, so switching notes tears down the editor and its ``EditorViewModel``. The previous body is released as a side effect. See <doc:NoteLifecycleAndDataFlow> for autosave.

## Topics

### Views

- ``NoteEditorView``
- ``MarkdownEditorView``
- ``MarkdownTextViewRepresentable``
- ``FrontmatterView``
- ``FilenameEditorView``
- ``TagsEditorView``
- ``FlowLayout``
- ``WikilinkPickerView``

### Text Processing

- ``MarkdownHighlighter``
- ``MarkdownToken``
- ``MarkdownPatterns``
- ``MarkdownListContinuation``
- ``TextFormatProxy``
