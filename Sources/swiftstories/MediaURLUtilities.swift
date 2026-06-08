import Foundation

/// Normalizes provider-specific media URL variants to a canonical key for deduplication.
/// - Parameter url: Raw media URL.
/// - Returns: Canonicalized key used for deduplication.
func canonicalStoryKey(for url: String) -> String {
    var normalized = url
    for suffix in ["", "2", "3", "4", "5", "6"] {
        normalized = normalized.replacingOccurrences(of: "/img\(suffix).php", with: "/media\(suffix).php")
        normalized = normalized.replacingOccurrences(of: "/video\(suffix).php", with: "/media\(suffix).php")
    }
    return normalized
}
