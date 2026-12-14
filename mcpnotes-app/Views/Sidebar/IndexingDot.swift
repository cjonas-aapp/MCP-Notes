import SwiftUI

#if os(macOS)
/// A small, pulsing accent-colored dot that signals background indexing activity.
///
/// A 6 pt circle whose opacity oscillates between 0.3 and 1.0 (0.7 s ease-in-out, autoreversing,
/// repeating forever) once the view appears. It is stateless with respect to the app: callers
/// decide when to show it (e.g. while ``NoteStore`` reports an in-progress indexing state).
///
/// **macOS-only**: the file is excluded from the iOS build via a platform filter in
/// `project.pbxproj` (RAG indexing does not exist on iOS) and is additionally wrapped in
/// `#if os(macOS)`.
struct IndexingDot: View {
    /// Animation driver; flipped to `true` in `onAppear` inside a repeating animation.
    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(Color.accentColor)
            .frame(width: 6, height: 6)
            .opacity(pulse ? 1.0 : 0.3)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
    }
}
#endif
