import Foundation

/// Validates a proposed note filename (without the .md extension).
///
/// Used by `FilenameEditorView` (macOS and iOS) before a rename is applied. Uses an allowlist
/// rather than a blocklist: Unicode letters, decimal digits, space, hyphen (`-`), underscore
/// (`_`) and period (`.`). Anything else — including `/`, `:`, `[`, `]` (which would break the
/// file system or `[[wikilinks]]`) — is rejected. Leading/trailing whitespace is trimmed before
/// checking. Pure static API; stateless.
public struct NoteFilenameValidator {
    /// Allowlisted characters: letters, decimal digits, and `" -_."`.
    private static let allowed: CharacterSet = {
        var cs = CharacterSet.letters
        cs.formUnion(.decimalDigits)
        cs.formUnion(CharacterSet(charactersIn: " -_."))
        return cs
    }()

    /// Maximum filename length in `Character`s (grapheme clusters), measured after trimming.
    public static let maxLength = 200

    /// Outcome of ``NoteFilenameValidator/validate(_:)``.
    public enum ValidationResult: Equatable {
        /// The name may be used.
        case valid
        /// The name is empty or whitespace-only.
        case empty
        /// The trimmed name exceeds ``NoteFilenameValidator/maxLength``.
        case tooLong
        /// The name contains a character outside the allowlist.
        case forbiddenCharacter
    }

    /// Validates a draft filename.
    ///
    /// Checks run in order (empty → too long → forbidden character); the first failure wins.
    /// Does not check for collisions with existing notes — callers handle that separately.
    ///
    /// - Parameter draft: Proposed filename without the `.md` extension.
    /// - Returns: The validation outcome.
    public static func validate(_ draft: String) -> ValidationResult {
        let s = draft.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return .empty }
        if s.count > maxLength { return .tooLong }
        if s.unicodeScalars.contains(where: { !allowed.contains($0) }) { return .forbiddenCharacter }
        return .valid
    }
}
