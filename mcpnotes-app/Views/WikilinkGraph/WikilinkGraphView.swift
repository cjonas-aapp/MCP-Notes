import SpriteKit
import SwiftUI

/// Bridges the SpriteKit graph (``GraphSKView`` + ``GraphSKScene``) into SwiftUI and keeps it in
/// sync with ``NoteStore``.
///
/// Responsibilities:
/// - Builds the view/scene once, wires pan and click gesture recognizers to the scene, and
///   installs a local `NSEvent` scroll-wheel monitor (scoped to this view's window) for zooming.
/// - Clicking a node sets ``NoteStore/selectedNoteID`` (via ``GraphSKScene/onTap``), which opens
///   that note in the main window's editor; conversely the store's selection is pushed into
///   ``GraphSKScene/selectedID`` on every update.
/// - Reloads the graph whenever the set/order of note ids changes, ``reloadID`` changes, or the
///   window becomes visible again (``GraphSKView/onWindowBecomeVisible``).
private struct GraphSKViewRepresentable: NSViewRepresentable {
    /// Source of notes, wikilink edges and the current selection.
    @Environment(NoteStore.self) private var store
    /// Bumped by ``WikilinkGraphView`` on appear to force a full reload.
    let reloadID: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Creates the ``GraphSKView``, presents a black, `.resizeFill` ``GraphSKScene``, and attaches
    /// pan/click gesture recognizers and the scroll-wheel zoom monitor.
    func makeNSView(context: Context) -> GraphSKView {
        let c = context.coordinator
        c.store = store
        let skv = GraphSKView()
        skv.ignoresSiblingOrder = true

        let scene = GraphSKScene()
        scene.scaleMode = .resizeFill
        scene.backgroundColor = .black
        scene.onTap = { [weak c] id in c?.store?.selectedNoteID = id }
        c.scene = scene
        skv.presentScene(scene)

        skv.addGestureRecognizer(NSPanGestureRecognizer(target: scene, action: #selector(GraphSKScene.handlePan(_:))))
        skv.addGestureRecognizer(NSClickGestureRecognizer(target: scene, action: #selector(GraphSKScene.handleClick(_:))))

        c.scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak skv, weak scene] event in
            guard let v = skv, v.window != nil, v.window == event.window else { return event }
            scene?.handleScroll(event: event, in: v)
            return nil
        }

        skv.onWindowBecomeVisible = { [weak c] in c?.reloadGraph() }

        return skv
    }

    /// Reloads the graph if the note-id list or ``reloadID`` changed since the last load, and
    /// forwards the store's current selection to the scene.
    func updateNSView(_ nsView: GraphSKView, context: Context) {
        let c = context.coordinator
        c.store = store

        let ids = store.notes.map(\.id)
        if c.loadedIDs != ids || c.reloadID != reloadID {
            c.loadedIDs = ids
            c.reloadID = reloadID
            c.reloadGraph()
        }

        c.scene?.selectedID = store.selectedNoteID
    }

    /// Removes the scroll-wheel event monitor; it would otherwise outlive the view.
    static func dismantleNSView(_ nsView: GraphSKView, coordinator: Coordinator) {
        if let m = coordinator.scrollMonitor { NSEvent.removeMonitor(m) }
        coordinator.scrollMonitor = nil
    }

    /// Long-lived state shared between `makeNSView`, `updateNSView` and the AppKit callbacks.
    final class Coordinator {
        /// The presented scene.
        var scene: GraphSKScene?
        /// Latest store reference (refreshed on every `updateNSView`).
        var store: NoteStore?
        /// Note ids (in store order) the graph was last loaded with; a change triggers a reload.
        var loadedIDs: [UUID] = []
        /// ``GraphSKViewRepresentable/reloadID`` value of the last load; `-1` forces the first load.
        var reloadID: Int = -1
        /// Token returned by `NSEvent.addLocalMonitorForEvents` for scroll-wheel zoom.
        var scrollMonitor: Any?

        /// Clears the scene synchronously, then asynchronously fetches all wikilink edges from
        /// ``NoteStore/allWikilinkEdges()`` (backed by the note index) and rebuilds the graph
        /// from the current ``NoteStore/notes``.
        func reloadGraph() {
            guard let scene, let store else { return }
            scene.clearImmediate()
            Task {
                let notes = store.notes
                let rawEdges = await store.allWikilinkEdges()
                scene.load(notes: notes, rawEdges: rawEdges)
            }
        }
    }
}

/// Root view of the separate "wikilink-graph" `Window` scene: an interactive, force-directed
/// graph of all notes (nodes) and the `[[wikilinks]]` between them (edges).
///
/// Opened from the sidebar toolbar ("Show Wikilink Graph"). Reads ``NoteStore`` from the
/// environment; nodes come from ``NoteStore/notes`` and edges from
/// ``NoteStore/allWikilinkEdges()``. Clicking a node selects that note in the main window.
/// Pan drags a node (or the camera on empty space), scroll wheel zooms around the cursor.
/// The rendering and physics live in ``GraphSKScene``; ``GraphSKView`` works around a
/// SpriteKit display-link bug when the window is closed and reopened.
///
/// **macOS-only**: all of `Views/WikilinkGraph/` is excluded from the iOS build via a platform
/// filter in `project.pbxproj`.
struct WikilinkGraphView: View {
    /// Injected so the representable has the store in its environment.
    @Environment(NoteStore.self) private var store
    /// Incremented on every appear to force the representable to reload the graph.
    @State private var reloadID = 0

    var body: some View {
        GraphSKViewRepresentable(reloadID: reloadID)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
            .onAppear { reloadID += 1 }
    }
}
