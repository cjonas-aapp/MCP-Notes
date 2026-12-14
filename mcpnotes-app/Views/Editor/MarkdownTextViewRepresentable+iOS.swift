import SwiftUI
import UIKit

// MARK: - iOS (UITextView-based MVP)
//
// Feature parity with macOS: syntax highlighting, wikilink/link tap navigation,
// list auto-continuation + renumbering, toolbar formatting via TextFormatProxy,
// inline image preview for `![[filename]]` embeds, pasted-image insertion,
// code-block background rendering and copy button.

/// Bridges the TextKit 2 Markdown text view into SwiftUI and hosts the ``FrontmatterView`` header
/// inside its scrolling content.
///
/// **Platform:** iOS only (iPhone and iPad). This file and `MarkdownTextViewRepresentable+macOS.swift`
/// are mutually exclusive via platform filters in `project.pbxproj` and declare the same struct name
/// and interface (`text`, `onTextChanged`, `onWikilinkTapped`, `notesDirectoryURL`, `formatProxy`,
/// `header`), so ``MarkdownEditorView`` uses it without platform checks. The two implementations
/// are at feature parity.
///
/// Produces a private `MarkdownTextView` (`UITextView` subclass — itself the scroll view). The
/// header is a `UIHostingController<FrontmatterView>` whose view is pinned to the text view's
/// `contentLayoutGuide` top/leading and `frameLayoutGuide` width, and whose controller is attached
/// as a child view controller once the text view is in a window. Unlike macOS (exclusion path),
/// space for the header is reserved through `textContainerInset.top`, which stays stable under
/// TextKit 2's viewport-based lazy layout.
///
/// Features: syntax highlighting via ``MarkdownHighlighter``, tap navigation for `[[wikilinks]]`
/// (via ``onWikilinkTapped``) and `[text](url)`/plain URLs (opened with `UIApplication`), list
/// auto-continuation and renumbering, toolbar formatting via ``formatProxy``, image paste, inline
/// `![[filename]]` previews, code-block backgrounds and copy buttons, interactive keyboard dismissal.
struct MarkdownTextViewRepresentable: UIViewRepresentable {
    /// The Markdown body. Written on every user edit; external changes replace the text storage.
    @Binding var text: String
    /// Called after every user edit (not for programmatic updates from SwiftUI).
    var onTextChanged: () -> Void
    /// Called with the note name when a `[[wikilink]]` is tapped.
    var onWikilinkTapped: ((String) -> Void)?
    /// Notes folder; enables image paste and inline `![[filename]]` previews when non-`nil`.
    var notesDirectoryURL: URL?
    /// Proxy whose handlers are registered here so the toolbar can format the text.
    var formatProxy: TextFormatProxy?
    /// Filename/tags header embedded at the top of the text view's scrollable content.
    var header: FrontmatterView

    /// Creates the coordinator that acts as the text view's delegate and owns the highlighter.
    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onTextChanged: onTextChanged)
    }

    /// Builds and configures the `MarkdownTextView` (no autocorrection/smart punctuation,
    /// interactive keyboard dismissal, 16 pt left inset aligned with the header), installs the
    /// link tap recognizer, registers the ``TextFormatProxy`` handlers, loads and highlights the
    /// initial text, and embeds the header hosting controller's view.
    func makeUIView(context: Context) -> UITextView {
        let textView = MarkdownTextView()
        textView.isEditable = true
        textView.isScrollEnabled = true
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.backgroundColor = .clear
        // Lets a downward drag anywhere in the body follow the finger and dismiss the keyboard,
        // matching Notes.app/Messages — UITextView is itself the scroll view, so this is native
        // UIScrollView behavior, no custom gesture recognizer needed.
        textView.keyboardDismissMode = .interactive
        // Left inset matches FrontmatterView's leading padding so body text (and its placeholder)
        // line up with the filename/tags header above it. Zero out the container's own
        // lineFragmentPadding (5pt by default) — otherwise it stacks on top of the inset and
        // shifts glyphs further right than the header.
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 4)
        textView.textContainer.lineFragmentPadding = 0
        textView.onWikilinkTapped = onWikilinkTapped
        textView.notesDirectoryURL = notesDirectoryURL
        textView.delegate = context.coordinator
        context.coordinator.textView = textView

        let tap = UITapGestureRecognizer(target: textView, action: #selector(MarkdownTextView.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = textView
        textView.addGestureRecognizer(tap)

        formatProxy?.register(
            wrap: { [weak textView] open, close in
                guard let tv = textView else { return }
                let sel = tv.selectedRange
                let nsStr = (tv.text ?? "") as NSString
                let targetRange: NSRange
                let replacement: String
                if sel.length > 0 {
                    let selected = nsStr.substring(with: sel)
                    if selected.contains("\n") {
                        let parts = selected.components(separatedBy: "\n")
                        replacement = parts.map { $0.isEmpty ? $0 : open + $0 + close }.joined(separator: "\n")
                    } else {
                        replacement = open + selected + close
                    }
                    targetRange = sel
                } else {
                    var lineRange = nsStr.lineRange(for: NSRange(location: sel.location, length: 0))
                    if lineRange.length > 0 && nsStr.character(at: lineRange.upperBound - 1) == 10 {
                        lineRange.length -= 1
                    }
                    targetRange = lineRange
                    replacement = open + nsStr.substring(with: lineRange) + close
                }
                tv.replaceText(in: targetRange, with: replacement)
                let cursor = targetRange.location + (replacement as NSString).length
                tv.selectedRange = NSRange(location: cursor, length: 0)
            },
            prefix: { [weak textView] prefix in
                guard let tv = textView else { return }
                let sel = tv.selectedRange
                let nsStr = (tv.text ?? "") as NSString
                let lineRange = nsStr.lineRange(for: sel)
                // Empty line, no selection: insert the marker right away and put the caret after it.
                if sel.length == 0,
                   nsStr.substring(with: lineRange).trimmingCharacters(in: .newlines).isEmpty {
                    tv.replaceText(in: NSRange(location: lineRange.location, length: 0), with: prefix)
                    let cursor = lineRange.location + (prefix as NSString).length
                    tv.selectedRange = NSRange(location: cursor, length: 0)
                    return
                }
                let parts = nsStr.substring(with: lineRange).components(separatedBy: "\n")
                let prefixed = parts.map { $0.isEmpty ? $0 : prefix + $0 }.joined(separator: "\n")
                tv.replaceText(in: lineRange, with: prefixed)
            },
            code: { [weak textView] in
                guard let tv = textView else { return }
                let sel = tv.selectedRange
                let nsStr = (tv.text ?? "") as NSString
                if sel.length > 0 {
                    let selected = nsStr.substring(with: sel)
                    if selected.contains("\n") {
                        tv.replaceText(in: sel, with: "```\n" + selected + "\n```")
                    } else {
                        tv.replaceText(in: sel, with: "`" + selected + "`")
                    }
                } else {
                    var lineRange = nsStr.lineRange(for: NSRange(location: sel.location, length: 0))
                    if lineRange.length > 0 && nsStr.character(at: lineRange.upperBound - 1) == 10 {
                        lineRange.length -= 1
                    }
                    let lineContent = nsStr.substring(with: lineRange)
                    let replacement = "```\n" + lineContent + "\n```"
                    tv.replaceText(in: lineRange, with: replacement)
                    let cursor = lineRange.location + (replacement as NSString).length
                    tv.selectedRange = NSRange(location: cursor, length: 0)
                }
            },
            insert: { [weak textView] text in
                guard let tv = textView else { return }
                let sel = tv.selectedRange
                tv.replaceText(in: sel, with: text)
                let cursor = sel.location + (text as NSString).length
                tv.selectedRange = NSRange(location: cursor, length: 0)
            }
        )

        let monoFont = UIFont.monospacedSystemFont(ofSize: UIFont.systemFontSize, weight: .regular)
        textView.markdownContentStorage?.textStorage?.setAttributedString(
            NSAttributedString(string: text, attributes: [.font: monoFont, .foregroundColor: UIColor.label])
        )
        context.coordinator.refreshHighlighting()

        // Host the SwiftUI frontmatter header as a subview of the text view's scrollable
        // content, so it scrolls with the body instead of staying pinned above it — mirrors
        // the macOS representable. UITextView is itself the UIScrollView, so pinning to its
        // contentLayoutGuide (not its own anchors) is what makes the subview scroll with content
        // while frameLayoutGuide keeps the header's width matched to the visible viewport.
        let headerHostingController = UIHostingController(rootView: header)
        // The header (filename/tags) never contains the focused responder — the body text view
        // does — but once it's a properly attached child view controller, SwiftUI applies its own
        // keyboard-avoidance to it regardless, which transiently changes its height as the keyboard
        // animates in/out. That transient headerHeight change fed into applyHeaderInset() below,
        // shifting textContainerInset.top and making the code-block background jump. Excluding
        // .keyboard from its safe area regions stops SwiftUI from reserving/avoiding that space.
        headerHostingController.safeAreaRegions = .container
        headerHostingController.view.translatesAutoresizingMaskIntoConstraints = false
        headerHostingController.view.backgroundColor = .clear
        textView.addSubview(headerHostingController.view)
        NSLayoutConstraint.activate([
            headerHostingController.view.topAnchor.constraint(equalTo: textView.contentLayoutGuide.topAnchor),
            headerHostingController.view.leadingAnchor.constraint(equalTo: textView.contentLayoutGuide.leadingAnchor),
            headerHostingController.view.widthAnchor.constraint(equalTo: textView.frameLayoutGuide.widthAnchor)
        ])
        context.coordinator.headerHostingController = headerHostingController
        textView.headerHostingView = headerHostingController.view
        textView.headerHostingController = headerHostingController
        textView.updatePlaceholderVisibility()

        return textView
    }

    /// Pushes new closures, header content and notes folder into the existing views. If ``text``
    /// differs from the text view's string (e.g. the note was reloaded after an external change),
    /// replaces the text storage — flagged with `isUpdatingFromSwiftUI` so the delegate doesn't echo
    /// it back as a user edit — re-highlights, and updates the placeholder.
    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.onTextChanged = onTextChanged
        context.coordinator.headerHostingController?.rootView = header
        if let mtv = context.coordinator.textView as? MarkdownTextView {
            mtv.onWikilinkTapped = onWikilinkTapped
            mtv.notesDirectoryURL = notesDirectoryURL
        }
        guard let textView = context.coordinator.textView,
              text != textView.text else { return }

        let monoFont = UIFont.monospacedSystemFont(ofSize: UIFont.systemFontSize, weight: .regular)
        context.coordinator.isUpdatingFromSwiftUI = true
        textView.markdownContentStorage?.textStorage?.setAttributedString(
            NSAttributedString(string: text, attributes: [.font: monoFont, .foregroundColor: UIColor.label])
        )
        context.coordinator.isUpdatingFromSwiftUI = false
        context.coordinator.refreshHighlighting()
        (textView as? MarkdownTextView)?.updatePlaceholderVisibility()
    }
}

private extension UITextView {
    /// Converts an `NSRange` to `UITextRange` and replaces its contents.
    ///
    /// Goes through `replace(_:withText:)`, so the change is undoable and triggers the delegate's
    /// `textViewDidChange(_:)` like a user edit. No-op if the range is out of bounds.
    /// - Parameters:
    ///   - range: UTF-16 range to replace.
    ///   - replacement: Text to insert.
    func replaceText(in range: NSRange, with replacement: String) {
        guard let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length),
              let textRange = self.textRange(from: start, to: end) else { return }
        replace(textRange, withText: replacement)
    }

    /// UITextView (unlike NSTextView) exposes `.textLayoutManager` but not `.textContentStorage`
    /// directly — it's reached via the layout manager's generic `textContentManager`.
    var markdownContentStorage: NSTextContentStorage? {
        textLayoutManager?.textContentManager as? NSTextContentStorage
    }
}

// MARK: - MarkdownTextView (iOS)

/// UITextView subclass with markdown-aware behaviour: code block background drawing and copy
/// button, click navigation for wikilinks/URLs, list auto-continuation, inline image preview
/// for `![[filename]]` embeds and pasted-image insertion. Mirrors the macOS `MarkdownTextView`
/// (NSTextView) feature set.
///
/// iOS only (the macOS file declares its own `NSTextView`-based `MarkdownTextView`). Differences
/// from macOS worth knowing:
/// - The header's height is reserved through `textContainerInset.top` (see ``applyHeaderInset()``),
///   re-read on every layout pass since it changes independently of width.
/// - Code-block backgrounds are real subviews rather than drawn in `draw(_:)`, to avoid torn frames
///   during keyboard-avoidance resizes (see ``updateCodeBlockBackgrounds()``).
/// - The placeholder is a `UILabel` pinned below the header, visible only at rest.
/// - Link navigation uses a simultaneous `UITapGestureRecognizer` (``handleTap(_:)``).
private final class MarkdownTextView: UITextView, UIGestureRecognizerDelegate {
    /// Called with the note name when a `[[wikilink]]` is tapped.
    var onWikilinkTapped: ((String) -> Void)?
    /// Notes folder used to save pasted images and resolve `![[filename]]` previews; both features
    /// are disabled when `nil`.
    var notesDirectoryURL: URL?
    /// Placeholder text shown by ``placeholderLabel`` when the document is empty.
    private let placeholderText = String(localized: "Start writing…")
    /// Full fenced code block ranges (including ``` lines), set by the coordinator from
    /// ``MarkdownHighlighter/codeFenceFullRanges``. Setting it rebuilds the background views.
    var codeBlockRanges: [NSRange] = [] {
        didSet { updateCodeBlockBackgrounds() }
    }
    /// Code block content ranges (excluding ``` lines), index-aligned with ``codeBlockRanges``;
    /// the text copied by each copy button.
    var codeContentRanges: [NSRange] = []
    /// Background subviews for `codeBlockRanges`, refreshed by `updateCodeBlockBackgrounds()`.
    private var codeBlockBackgroundViews: [UIView] = []
    /// Currently installed inline image preview views.
    private var imageViews: [UIImageView] = []
    /// Currently installed copy buttons, one per code block; tag = block index.
    private var copyButtons: [UIButton] = []
    /// Width at the last width-triggered layout pass; gates rebuilding backgrounds, previews and
    /// copy buttons to once per width change.
    private var lastLayoutWidth: CGFloat = 0

    /// Weak ref to the hosted frontmatter header's view; assigning it pins `placeholderLabel`
    /// directly below it via Auto Layout, and its height is also read on every layout pass (not
    /// gated on width change, since header height changes independent of width — e.g. entering
    /// filename-edit mode) to keep `headerHeight`/`textContainerInset` in sync for text layout.
    weak var headerHostingView: UIView? {
        didSet {
            placeholderTopConstraint?.isActive = false
            guard let headerHostingView else { return }
            let constraint = placeholderLabel.topAnchor.constraint(
                equalTo: headerHostingView.bottomAnchor, constant: baseTopInset
            )
            constraint.isActive = true
            placeholderTopConstraint = constraint
        }
    }
    /// Last measured height of the hosted header; reserved via ``applyHeaderInset()``.
    private var headerHeight: CGFloat = 0
    /// Top text inset without the header; also the gap between header and placeholder.
    private let baseTopInset: CGFloat = 8

    /// The frontmatter header's hosting controller. Its view is added as a plain subview (see
    /// `makeUIView` below), but never wired into a parent view controller until `didMoveToWindow`
    /// runs `attachHeaderControllerIfNeeded()` — without that, SwiftUI's environment (focus system,
    /// trait collection) inside the header isn't properly connected to the rest of the UIKit
    /// hierarchy, which is the root cause behind the FocusState/hit-testing quirks documented on
    /// `FilenameEditorView+iOS.swift` and `TagsEditorView.swift` (nested-hosting FocusState memory
    /// note): taps on controls inside the header could fall through and also be recognized by this
    /// text view's own tap-to-place-cursor behavior underneath, stealing first responder.
    weak var headerHostingController: UIViewController?

    /// Walks the responder chain to the first enclosing view controller.
    /// - Returns: The nearest `UIViewController`, or `nil` if not in a controller hierarchy.
    private func nearestViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let viewController = current as? UIViewController { return viewController }
            responder = current.next
        }
        return nil
    }

    /// Adds ``headerHostingController`` as a child of the nearest view controller (once), so the
    /// header's SwiftUI environment is connected to the UIKit hierarchy.
    private func attachHeaderControllerIfNeeded() {
        guard let headerHostingController, headerHostingController.parent == nil,
              let parentViewController = nearestViewController() else { return }
        parentViewController.addChild(headerHostingController)
        headerHostingController.didMove(toParent: parentViewController)
    }

    /// Removes ``headerHostingController`` from its parent view controller, if attached.
    private func detachHeaderController() {
        guard let headerHostingController, headerHostingController.parent != nil else { return }
        headerHostingController.willMove(toParent: nil)
        headerHostingController.removeFromParent()
    }

    /// A real subview (unlike the old manual `draw(_:)` text) whose position is pinned via Auto
    /// Layout to the hosted header's bottom, so it reflows for free whenever the header resizes
    /// (filename-edit mode, tag wrapping, …) instead of needing hand-rolled `setNeedsDisplay()`
    /// calls kept in sync with every place `textContainerInset`/the header height can change.
    private lazy var placeholderLabel: UILabel = {
        let label = UILabel()
        label.text = placeholderText
        // Matches the size of the tags field placeholder (FrontmatterView applies .callout to it).
        label.font = .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
        label.textColor = .placeholderText
        label.numberOfLines = 0
        label.isUserInteractionEnabled = false
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: frameLayoutGuide.leadingAnchor, constant: textContainerInset.left),
            label.trailingAnchor.constraint(equalTo: frameLayoutGuide.trailingAnchor, constant: -textContainerInset.right - 4)
        ])
        return label
    }()
    /// Constraint pinning ``placeholderLabel`` below the header; replaced when ``headerHostingView`` is set.
    private var placeholderTopConstraint: NSLayoutConstraint?

    /// Shown only once fully at rest (not editing, keyboard fully dismissed) — driven by explicit
    /// calls to `updatePlaceholderVisibility()` from the coordinator's delegate methods and the
    /// keyboard notifications below, rather than checked mid-transition, so it never has to
    /// reposition itself while the keyboard is still animating.
    private var isKeyboardVisible = false
    /// Tokens for the keyboard show/hide observers; re-registered on every window change.
    private var keyboardObservers: [NSObjectProtocol] = []

    /// Attaches the header controller and registers keyboard observers when entering a window;
    /// detaches the header controller when leaving it.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        keyboardObservers.forEach(NotificationCenter.default.removeObserver)
        keyboardObservers.removeAll()
        guard window != nil else {
            detachHeaderController()
            return
        }
        attachHeaderControllerIfNeeded()
        let center = NotificationCenter.default
        keyboardObservers.append(center.addObserver(
            forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.isKeyboardVisible = true
            self?.updatePlaceholderVisibility()
        })
        keyboardObservers.append(center.addObserver(
            forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.isKeyboardVisible = false
            self?.updatePlaceholderVisibility()
        })
    }

    deinit {
        keyboardObservers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Shows the placeholder only when the text is empty, the view isn't first responder, and the
    /// keyboard isn't visible.
    func updatePlaceholderVisibility() {
        placeholderLabel.isHidden = !(text ?? "").isEmpty || isFirstResponder || isKeyboardVisible
    }

    /// On every pass, syncs ``headerHeight`` with the header view's height (applying the inset when
    /// it changed by more than 0.5 pt). Only on a width change (> 1 pt), rebuilds code-block
    /// backgrounds, image previews and copy buttons on the next run-loop turn.
    override func layoutSubviews() {
        super.layoutSubviews()
        if let headerHostingView, abs(headerHostingView.frame.height - headerHeight) > 0.5 {
            headerHeight = headerHostingView.frame.height
            applyHeaderInset()
        }
        let w = bounds.width
        guard abs(w - lastLayoutWidth) > 1 else { return }
        lastLayoutWidth = w
        DispatchQueue.main.async { [weak self] in
            self?.updateCodeBlockBackgrounds()
            self?.updateImagePreviews()
            self?.updateCopyButtons()
        }
    }

    /// Reserves space for the header via `textContainerInset.top` (rather than an exclusion
    /// path) so the first line of text lays out below it and the caret in an empty note still
    /// starts in the right place. A static inset — unlike an exclusion path — isn't sensitive to
    /// TextKit 2's viewport-based lazy layout for long documents: retroactively changing
    /// `exclusionPaths` after the initial viewport has been laid out let the viewport's anchor
    /// desync from the reserved region, so long notes opened straight into the body with the
    /// header pushed out of view instead of scrolling to show it. `textContainerInset` shifts the
    /// whole container uniformly and is unaffected by viewport chunking.
    private func applyHeaderInset() {
        var inset = textContainerInset
        inset.top = baseTopInset + headerHeight
        textContainerInset = inset
        updateCodeBlockBackgrounds()
    }

    // MARK: Code block background

    /// Positions a real background `UIView` per fenced code block, instead of hand-drawing them
    /// in `draw(_:)`. SwiftUI's automatic keyboard avoidance repeatedly resizes this text view's
    /// bounds while the keyboard animates in; a manual `draw(_:)` fill has to be re-triggered on
    /// every one of those bounds changes (else the old bitmap gets visibly stretched to fit each
    /// new size), and forcing that redraw synchronously *during* the live CoreAnimation-driven
    /// resize could composite a torn frame: one block's background flashing missing, another
    /// ballooning to cover unrelated text, for a single frame before snapping back — reproduced
    /// even with geometry cached ahead of time, so it wasn't a stale-data bug, it was the forced
    /// live redraw itself racing the animation. Real subviews (like the copy buttons, which never
    /// showed this) aren't part of the view's own drawn backing store, so
    /// they're simply uninvolved in that compositing race — moving the background into the same
    /// category sidesteps the problem instead of chasing it further.
    func updateCodeBlockBackgrounds() {
        codeBlockBackgroundViews.forEach { $0.removeFromSuperview() }
        codeBlockBackgroundViews = []

        guard !codeBlockRanges.isEmpty,
              let layoutManager = textLayoutManager,
              let contentStorage = markdownContentStorage else { return }

        let originX = textContainerInset.left
        let originY = textContainerInset.top
        let topPad: CGFloat = 2
        let bottomPad: CGFloat = -6
        let leftMargin: CGFloat = 8
        let rightMargin: CGFloat = 10

        for nsRange in codeBlockRanges {
            let base = contentStorage.documentRange.location
            guard let startLoc = contentStorage.location(base, offsetBy: nsRange.location),
                  let endLoc = contentStorage.location(startLoc, offsetBy: nsRange.length) else { continue }

            var minY: CGFloat = .greatestFiniteMagnitude
            var maxY: CGFloat = -.greatestFiniteMagnitude

            layoutManager.enumerateTextLayoutFragments(from: startLoc, options: [.ensuresLayout]) { fragment in
                if let elemRange = fragment.textElement?.elementRange,
                   elemRange.location.compare(endLoc) != .orderedAscending { return false }
                let frame = fragment.layoutFragmentFrame.offsetBy(dx: originX, dy: originY)
                minY = min(minY, frame.minY)
                maxY = max(maxY, frame.maxY)
                return true
            }

            guard minY < maxY else { continue }

            let blockView = UIView(frame: CGRect(
                x: bounds.minX + leftMargin,
                y: minY - topPad,
                width: bounds.width - leftMargin - rightMargin,
                height: (maxY - minY) + topPad + bottomPad
            ))
            blockView.backgroundColor = UIColor.systemGray.withAlphaComponent(0.10)
            blockView.layer.cornerRadius = 6
            blockView.isUserInteractionEnabled = false
            insertSubview(blockView, at: 0)
            codeBlockBackgroundViews.append(blockView)
        }
    }

    // MARK: Copy button

    /// Rebuilds the 32 pt copy button for every code block in ``codeBlockRanges``, placed at the
    /// top-right of each block. Each button's `tag` is the block index into ``codeContentRanges``.
    /// Forces layout of each block's fragments to find its top edge.
    func updateCopyButtons() {
        copyButtons.forEach { $0.removeFromSuperview() }
        copyButtons = []

        guard !codeBlockRanges.isEmpty,
              let layoutManager = textLayoutManager,
              let contentStorage = markdownContentStorage else { return }

        let originX = textContainerInset.left
        let originY = textContainerInset.top
        let topPad: CGFloat = 2
        let rightMargin: CGFloat = 10
        let buttonSize: CGFloat = 32
        let buttonPad: CGFloat = 4

        for (index, nsRange) in codeBlockRanges.enumerated() {
            let base = contentStorage.documentRange.location
            guard let startLoc = contentStorage.location(base, offsetBy: nsRange.location),
                  let endLoc = contentStorage.location(startLoc, offsetBy: nsRange.length) else { continue }

            var minY: CGFloat = .greatestFiniteMagnitude
            layoutManager.enumerateTextLayoutFragments(from: startLoc, options: [.ensuresLayout]) { fragment in
                if let elemRange = fragment.textElement?.elementRange,
                   elemRange.location.compare(endLoc) != .orderedAscending { return false }
                minY = min(minY, fragment.layoutFragmentFrame.offsetBy(dx: originX, dy: originY).minY)
                return true
            }
            guard minY < .greatestFiniteMagnitude else { continue }

            let button = UIButton(type: .system)
            let symConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .regular)
            button.setImage(UIImage(systemName: "doc.on.doc", withConfiguration: symConfig), for: .normal)
            button.tintColor = .secondaryLabel
            button.tag = index
            button.addTarget(self, action: #selector(copyCodeBlock(_:)), for: .touchUpInside)
            button.layer.cornerRadius = 4
            button.backgroundColor = UIColor.systemGray.withAlphaComponent(0.15)
            button.frame = CGRect(
                x: bounds.width - rightMargin - buttonSize - buttonPad,
                y: minY - topPad + buttonPad,
                width: buttonSize,
                height: buttonSize
            )
            addSubview(button)
            copyButtons.append(button)
        }
    }

    /// Copies the code block content (without fence lines, trimmed of surrounding newlines) for the
    /// sender's `tag` to the general pasteboard and plays the copy feedback.
    @objc private func copyCodeBlock(_ sender: UIButton) {
        let index = sender.tag
        guard index < codeContentRanges.count else { return }
        let nsRange = codeContentRanges[index]
        let nsStr = (text ?? "") as NSString
        guard nsRange.location + nsRange.length <= nsStr.length else { return }
        let content = nsStr.substring(with: nsRange).trimmingCharacters(in: .newlines)
        UIPasteboard.general.string = content
        animateCopyFeedback(on: sender)
    }

    /// Brief press-down bounce plus a checkmark swap so the tap reads as "copied", not just a
    /// silent pasteboard write — mirrors the transient confirmation macOS gets for free from
    /// the button's native highlight state.
    private func animateCopyFeedback(on button: UIButton) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        UIView.animate(withDuration: 0.1, animations: {
            button.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        }, completion: { _ in
            UIView.animate(withDuration: 0.15) {
                button.transform = .identity
            }
        })

        let symConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let originalImage = button.image(for: .normal)
        UIView.transition(with: button, duration: 0.15, options: .transitionCrossDissolve, animations: {
            button.setImage(UIImage(systemName: "checkmark", withConfiguration: symConfig), for: .normal)
            button.tintColor = .systemGreen
        })

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak button] in
            guard let button else { return }
            UIView.transition(with: button, duration: 0.15, options: .transitionCrossDissolve, animations: {
                button.setImage(originalImage, for: .normal)
                button.tintColor = .secondaryLabel
            })
        }
    }

    // MARK: Image previews

    /// Renders inline previews for `![[filename]]` embeds by reserving vertical space via
    /// paragraph spacing (same technique as the macOS counterpart) and overlaying `UIImageView`s
    /// positioned from TextKit 2 layout-fragment frames.
    func updateImagePreviews() {
        imageViews.forEach { $0.removeFromSuperview() }
        imageViews = []

        guard let textStorage = markdownContentStorage?.textStorage else { return }
        let fullRange = NSRange(location: 0, length: (textStorage.string as NSString).length)
        if fullRange.length > 0 {
            textStorage.removeAttribute(.paragraphStyle, range: fullRange)
        }

        guard let notesDir = notesDirectoryURL,
              let layoutManager = textLayoutManager,
              let contentStorage = markdownContentStorage else { return }

        let str = textStorage.string
        let nsStr = str as NSString
        let matchRange = NSRange(location: 0, length: nsStr.length)
        guard matchRange.length > 0 else { return }

        struct ImageEntry {
            let lineRange: NSRange
            let image: UIImage
            let displaySize: CGSize
            let spacing: CGFloat
        }

        let maxW = max(bounds.width - 20, 100)
        let maxH = max(bounds.height - 40, 100)
        let topGap: CGFloat = 6
        let bottomGap: CGFloat = 6
        var entries: [ImageEntry] = []

        MarkdownPatterns.imageWikilinkRx.enumerateMatches(in: str, range: matchRange) { m, _, _ in
            guard let m else { return }
            let raw = nsStr.substring(with: m.range)
            let filename = String(raw.dropFirst(3).dropLast(2))
            let imageURL = notesDir.appendingPathComponent(filename)
            guard let data = try? Data(contentsOf: imageURL),
                  let image = UIImage(data: data),
                  image.size.width > 0, image.size.height > 0 else { return }
            let scale = min(min(maxW / image.size.width, maxH / image.size.height), 1.0)
            let displaySize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            entries.append(ImageEntry(
                lineRange: nsStr.lineRange(for: m.range),
                image: image,
                displaySize: displaySize,
                spacing: topGap + displaySize.height + bottomGap
            ))
        }

        guard !entries.isEmpty else { return }

        let originX = textContainerInset.left
        let originY = textContainerInset.top
        let base = contentStorage.documentRange.location

        // Compute line bottom Y values before adding paragraph spacing.
        // Each image's spacing shifts all subsequent lines; cumulativeShift corrects for this.
        var lineBottoms: [CGFloat] = []
        var cumulativeShift: CGFloat = 0

        for entry in entries {
            guard entry.lineRange.length > 0,
                  let startLoc = contentStorage.location(base, offsetBy: entry.lineRange.location),
                  let endLoc = contentStorage.location(startLoc, offsetBy: entry.lineRange.length) else {
                lineBottoms.append(0)
                cumulativeShift += entry.spacing
                continue
            }

            var rawMaxY: CGFloat = 0
            layoutManager.enumerateTextLayoutFragments(from: startLoc, options: [.ensuresLayout]) { fragment in
                if let elemRange = fragment.textElement?.elementRange,
                   elemRange.location.compare(endLoc) != .orderedAscending { return false }
                let frame = fragment.layoutFragmentFrame.offsetBy(dx: originX, dy: originY)
                rawMaxY = max(rawMaxY, frame.maxY)
                return true
            }

            lineBottoms.append(rawMaxY + cumulativeShift)
            cumulativeShift += entry.spacing
        }

        // Reserve vertical space for each image via paragraph spacing
        for entry in entries {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = entry.spacing
            textStorage.addAttribute(.paragraphStyle, value: style, range: entry.lineRange)
        }

        // Position image views after layout updates
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            for (entry, lineBottom) in zip(entries, lineBottoms) {
                guard lineBottom > 0 else { continue }
                let iv = UIImageView(image: entry.image)
                iv.contentMode = .scaleAspectFit
                iv.layer.cornerRadius = 4
                iv.clipsToBounds = true
                iv.frame = CGRect(
                    x: originX + 2,
                    y: lineBottom + topGap,
                    width: entry.displaySize.width,
                    height: entry.displaySize.height
                )
                self.addSubview(iv)
                self.imageViews.append(iv)
            }
        }
    }

    // MARK: Paste image

    /// Enables Paste when the pasteboard holds images and a notes folder is set.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), notesDirectoryURL != nil, UIPasteboard.general.hasImages {
            return true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    /// Pastes an image as a file: writes it as `Pasted image <yyyyMMddHHmmss>[-n].png` into
    /// ``notesDirectoryURL`` (uniquified) and inserts an `![[filename]]` embed at the selection.
    /// Falls back to the normal paste when there's no image, no notes folder, or the write fails.
    override func paste(_ sender: Any?) {
        guard let notesDir = notesDirectoryURL,
              let pngData = Self.imagePNGData(from: .general) else {
            super.paste(sender)
            return
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMddHHmmss"
        let timestamp = formatter.string(from: Date())
        var filename = "Pasted image \(timestamp).png"
        var fileURL = notesDir.appendingPathComponent(filename)
        var counter = 1
        while FileManager.default.fileExists(atPath: fileURL.path) {
            filename = "Pasted image \(timestamp)-\(counter).png"
            fileURL = notesDir.appendingPathComponent(filename)
            counter += 1
        }

        guard (try? pngData.write(to: fileURL)) != nil else {
            super.paste(sender)
            return
        }

        let wikilink = "![[\(filename)]]"
        let sel = selectedRange
        replaceText(in: sel, with: wikilink)
        selectedRange = NSRange(location: sel.location + (wikilink as NSString).length, length: 0)
    }

    /// Extracts PNG data from the pasteboard (raw `public.png`, else any image re-encoded as PNG).
    /// - Parameter pb: The pasteboard to read.
    /// - Returns: PNG-encoded data, or `nil` if the pasteboard holds no image.
    private static func imagePNGData(from pb: UIPasteboard) -> Data? {
        if let data = pb.data(forPasteboardType: "public.png") {
            return data
        }
        if let image = pb.image, let data = image.pngData() {
            return data
        }
        return nil
    }

    // MARK: List continuation

    /// Continues Markdown lists when a newline is typed, using
    /// ``MarkdownListContinuation/info(for:)``: on a list item with content, inserts the newline
    /// followed by the next marker; on an empty item, removes the marker instead (ending the list).
    /// All other input is passed through unchanged.
    override func insertText(_ text: String) {
        guard text == "\n" else {
            super.insertText(text)
            return
        }
        let sel = selectedRange
        let nsStr = (self.text ?? "") as NSString
        let lineRange = nsStr.lineRange(for: NSRange(location: sel.location, length: 0))
        let line = nsStr.substring(with: lineRange)

        guard let (prefixLen, continuation) = MarkdownListContinuation.info(for: line) else {
            super.insertText(text)
            return
        }

        let body = String(line.dropFirst(prefixLen)).trimmingCharacters(in: .newlines).trimmingCharacters(in: CharacterSet(charactersIn: "~"))
        if body.isEmpty {
            replaceText(in: NSRange(location: lineRange.location, length: prefixLen), with: "")
        } else {
            super.insertText(text)
            replaceText(in: selectedRange, with: continuation)
        }
    }

    /// Scans all lines and renumbers any numbered list sections where items are out of sequence.
    /// Applied directly to textStorage to avoid re-entering the UITextViewDelegate change pipeline.
    fileprivate func renumberAllLists() {
        let replacements = MarkdownListContinuation.renumberingReplacements(in: text ?? "")
        guard !replacements.isEmpty else { return }
        for (range, replacement) in replacements.reversed() {
            markdownContentStorage?.textStorage?.replaceCharacters(in: range, with: replacement)
        }
    }

    // MARK: Click navigation

    /// Lets our wikilink/link tap recognizer coexist with UITextView's own tap-to-place-cursor
    /// gesture — without this, only one of the two would ever recognize a plain single tap.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    /// Navigates links on a tap in the body: a `[[wikilink]]` calls ``onWikilinkTapped`` with the
    /// inner name; otherwise a `[text](url)` link or plain URL is opened with `UIApplication`.
    /// Taps inside the header are ignored. Runs alongside UITextView's own cursor placement.
    @objc fileprivate func handleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        let point = gesture.location(in: self)
        // Taps on the header (filename/tags) also reach this recognizer since the header is a
        // subview of the text view; `closestPosition` would then resolve to offset 0 and trigger
        // a link on the first line of the body.
        if let headerHostingView, headerHostingView.frame.contains(point) { return }
        guard let position = closestPosition(to: point) else { return }
        let charIdx = offset(from: beginningOfDocument, to: position)
        let str = text ?? ""
        let nsStr = str as NSString
        let fullRange = NSRange(location: 0, length: nsStr.length)
        guard charIdx != NSNotFound, charIdx >= 0, charIdx <= nsStr.length else { return }

        var handled = false

        // Wikilinks: [[Note Name]]
        MarkdownPatterns.wikilinkRx.enumerateMatches(in: str, range: fullRange) { m, _, stop in
            guard let m, NSLocationInRange(charIdx, m.range) else { return }
            let nameRange = NSRange(location: m.range.location + 2, length: m.range.length - 4)
            guard nameRange.length > 0 else { return }
            self.onWikilinkTapped?(nsStr.substring(with: nameRange))
            handled = true
            stop.pointee = true
        }
        guard !handled else { return }

        // Markdown links: [text](url)
        MarkdownPatterns.linkRx.enumerateMatches(in: str, range: fullRange) { m, _, stop in
            guard let m, NSLocationInRange(charIdx, m.range), m.numberOfRanges > 1 else { return }
            let urlRange = m.range(at: 1)
            guard urlRange.location != NSNotFound, urlRange.length > 0 else { return }
            if let url = URL(string: nsStr.substring(with: urlRange)) {
                UIApplication.shared.open(url)
            }
            handled = true
            stop.pointee = true
        }
        guard !handled else { return }

        // Plain URLs: https://...
        MarkdownPatterns.plainUrlRx.enumerateMatches(in: str, range: fullRange) { m, _, stop in
            guard let m, NSLocationInRange(charIdx, m.range) else { return }
            if let url = URL(string: nsStr.substring(with: m.range)) {
                UIApplication.shared.open(url)
            }
            stop.pointee = true
        }
    }
}

// MARK: - Coordinator (iOS)

extension MarkdownTextViewRepresentable {
    /// `UITextViewDelegate` that syncs user edits back to SwiftUI, re-runs highlighting and the
    /// derived code-block/image state after every change, and keeps the placeholder in sync.
    final class Coordinator: NSObject, UITextViewDelegate {
        /// Binding to the representable's text; written on every user edit.
        var text: Binding<String>
        /// Latest edit callback; refreshed in `updateUIView`.
        var onTextChanged: () -> Void
        /// The managed text view (a `MarkdownTextView`).
        weak var textView: UITextView?
        /// Strong owner of the header's hosting controller (the text view only holds it weakly);
        /// its `rootView` is replaced in `updateUIView`.
        var headerHostingController: UIHostingController<FrontmatterView>?
        /// `true` while `updateUIView` replaces the text storage, so ``textViewDidChange(_:)``
        /// doesn't treat that as a user edit.
        var isUpdatingFromSwiftUI = false
        /// Re-entrancy guard while list renumbering mutates the text storage.
        private var isRenumbering = false
        /// Syntax highlighter; also the source of code fence ranges.
        private var highlighter = MarkdownHighlighter()

        /// - Parameters:
        ///   - text: Binding to the Markdown body.
        ///   - onTextChanged: Called after each user edit.
        init(text: Binding<String>, onTextChanged: @escaping () -> Void) {
            self.text = text
            self.onTextChanged = onTextChanged
        }

        /// Handles a user edit: updates the placeholder, renumbers numbered lists in place, writes
        /// the text to the binding, calls `onTextChanged` (autosave), and re-highlights. Ignored
        /// during SwiftUI-driven updates and renumbering.
        func textViewDidChange(_ textView: UITextView) {
            (textView as? MarkdownTextView)?.updatePlaceholderVisibility()
            guard !isUpdatingFromSwiftUI, !isRenumbering else { return }
            isRenumbering = true
            (textView as? MarkdownTextView)?.renumberAllLists()
            isRenumbering = false
            text.wrappedValue = textView.text
            onTextChanged()
            refreshHighlighting()
        }

        /// Recomputes code fences and applies highlighting, then updates code block ranges (which
        /// rebuilds their backgrounds) and image previews; copy buttons are rebuilt on the next
        /// run-loop turn.
        func refreshHighlighting() {
            guard let tv = textView else { return }
            highlighter.recomputeCodeFenceRanges(in: tv.text ?? "")
            highlighter.applyHighlights(to: tv)
            if let mtv = tv as? MarkdownTextView {
                mtv.codeBlockRanges = highlighter.codeFenceFullRanges
                mtv.codeContentRanges = highlighter.codeFenceRanges
                mtv.updateImagePreviews()
                DispatchQueue.main.async { mtv.updateCopyButtons() }
            }
        }

        /// UIKit only repaints the newly-exposed strip of a `UIScrollView`'s drawRect content
        /// on scroll, not the whole visible area — so the code-block background (painted in
        /// `draw(_:)`) is left partially stale whenever the view scrolls, e.g. when the system
        /// auto-scrolls to keep the caret visible above the keyboard. Force a full repaint here.
        ///
        /// - Note: Code-block backgrounds are now real subviews (see
        ///   `MarkdownTextView.updateCodeBlockBackgrounds()`), not drawn in `draw(_:)`, so this
        ///   repaint is likely no longer required for them.
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            (textView as? MarkdownTextView)?.setNeedsDisplay()
        }

        /// The placeholder is only shown while not first responder (see `updatePlaceholderVisibility()`),
        /// so becoming / resigning first responder must update it right away.
        func textViewDidBeginEditing(_ textView: UITextView) {
            (textView as? MarkdownTextView)?.updatePlaceholderVisibility()
        }

        /// Updates the placeholder after resigning first responder.
        func textViewDidEndEditing(_ textView: UITextView) {
            (textView as? MarkdownTextView)?.updatePlaceholderVisibility()
        }
    }
}
