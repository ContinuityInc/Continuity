import Foundation

/// Defense-in-depth for on-disk cache relative paths. Writers normally emit a single basename
/// (video ID + extension, UUID artwork name), but readers must not trust SwiftData / persisted
/// strings — a corrupted `..`/`/` component would otherwise resolve outside the cache directory
/// (still sandboxed, but wrong).
public enum CachePath {
    /// Allowed audio/stem container extensions (lowercase, no dot).
    public static let allowedContainers: Set<String> = [
        "m4a", "mp4", "webm", "mp3", "wav", "caf", "aiff", "aif", "aac", "mov"
    ]

    /// True when `name` is a single path component with no traversal / separator characters.
    public static func isSafeFileName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        if name.contains("/") || name.contains("\\") || name.contains("\0") { return false }
        // Reject Windows-style drive prefixes and hidden traversal like "....".
        if name.contains(":") { return false }
        return true
    }

    /// Lowercased alphanumeric container, or `nil` when the value is not in the allowlist.
    public static func sanitizedContainer(_ container: String) -> String? {
        let trimmed = container.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard allowedContainers.contains(trimmed) else { return nil }
        return trimmed
    }

    /// Prefer a known-good container; fall back to `m4a` when the source reports nonsense.
    public static func coercedContainer(_ container: String) -> String {
        sanitizedContainer(container) ?? "m4a"
    }

    /// Sentinel basename used when a persisted cache key fails `isSafeFileName`.
    /// Collapsing every unsafe key onto one name is intentional: writers must not
    /// interpolate a `../` SwiftData value into a path, even if two corrupt keys collide.
    public static let rejectedFileName = "rejected"

    /// Same rule `AudioCache.fileURL` and `StemCache` writers use: a corrupted
    /// `Track.stemKey` / video ID becomes `rejected` instead of a traversal path.
    public static func safeCacheKey(_ key: String) -> String {
        isSafeFileName(key) ? key : rejectedFileName
    }

    /// Cache key from a stem file's base name (`"<key>-vocals"` / `"<key>-accompaniment"`).
    ///
    /// Suffix-only on purpose: a YouTube video ID can itself contain `-vocals` /
    /// `-accompaniment` as a substring, so anywhere-in-name matching would mangle
    /// the key and the sweep/budget logic built on it would misclassify — or delete —
    /// valid stems. (`abcd-vocals` is a legal 11-character video ID.)
    public static func stemKey(fromBaseName base: String) -> String? {
        for marker in ["-vocals", "-accompaniment"] where base.hasSuffix(marker) {
            return String(base.dropLast(marker.count))
        }
        return nil
    }
}
