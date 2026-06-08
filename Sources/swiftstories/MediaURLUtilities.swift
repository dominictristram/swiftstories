import Foundation

/// Browser-like HTTP headers used for requests to scraping backends.
let browserHeaders: [String: String] = [
    "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
    "Accept-Language": "en-US,en;q=0.9",
]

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
