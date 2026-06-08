import Foundation
import SwiftSoup

/// HTML parsing utilities for extracting story and highlight media data from backend pages.
enum StoryParser {

    /// Parses media URLs from backend HTML response content.
    /// - Parameters:
    ///   - page: Raw HTML page content.
    ///   - apiBase: Backend API base URL.
    /// - Returns: Ordered list of media URLs.
    static func parseContent(_ page: String, apiBase: String) -> [String] {
        var contentLinks: [String] = []
        guard let doc = try? SwiftSoup.parse(page) else { return contentLinks }

        // insta-stories-viewer.com: img src with cdn proxy URLs (exclude profile avatar)
        if apiBase.contains("insta-stories-viewer") {
            let imgs = (try? doc.select("img[src*='cdn.insta-stories-viewer.com/img.php']:not(.profile__avatar-pic):not(.popup__avatar-pic)")) ?? Elements()
            var seen = Set<String>()
            for img in imgs.array() {
                guard let src = try? img.attr("src"),
                      src.hasPrefix("http"),
                      !seen.contains(src)
                else { continue }
                seen.insert(src)
                contentLinks.append(src)
            }
            return contentLinks
        }

        // insta-stories.com / anonyig style: div.download-story-container with onclick
        let containers = (try? doc.select("div.download-story-container")) ?? Elements()
        let pattern = try! NSRegularExpression(pattern: #"(https://scontent\S+)(.*?)'"#, options: [])

        for div in containers.array() {
            guard let link = try? div.select("a.download-story").first(),
                  let onclick = try? link.attr("onclick")
            else { continue }
            let range = NSRange(onclick.startIndex..., in: onclick)
            guard let match = pattern.firstMatch(in: onclick, options: [], range: range),
                  let urlRange = Range(match.range(at: 1), in: onclick)
            else { continue }
            var url = String(onclick[urlRange])
            url = url
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"")
            contentLinks.append(url)
        }
        return contentLinks
    }

    /// Parses story tile metadata from `insta-stories-viewer` page markup.
    /// - Parameter page: Raw HTML page content.
    /// - Returns: Unique story URLs paired with inferred video flag.
    static func parseViewerStoryItems(_ page: String) -> [(url: String, isVideo: Bool)] {
        var items: [(url: String, isVideo: Bool)] = []
        guard let doc = try? SwiftSoup.parse(page) else { return items }
        let links = (try? doc.select(".profile__tabs-media-item-link.show-modal[data-type='stories']")) ?? Elements()
        var indexByKey: [String: Int] = [:]

        for el in links.array() {
            guard let content = try? el.attr("data-content"), !content.isEmpty else { continue }
            let mediaType = ((try? el.attr("data-media-type")) ?? "").lowercased()
            let filename = ((try? el.attr("data-filename")) ?? "").lowercased()
            let isVideo = mediaType == "video" || filename.hasSuffix(".mp4")
            let key = canonicalStoryKey(for: content)
            if let existingIdx = indexByKey[key] {
                let existing = items[existingIdx]
                let existingIsImgURL = existing.url.contains("/img")
                let incomingIsVideoURL = content.contains("/video")
                if (isVideo && !existing.isVideo) || (incomingIsVideoURL && existingIsImgURL) {
                    items[existingIdx] = (content, true)
                }
                continue
            }
            indexByKey[key] = items.count
            items.append((content, isVideo))
        }
        return items
    }

    /// Parses highlight group links and display names from page HTML.
    /// - Parameters:
    ///   - page: Raw HTML page content.
    ///   - apiBase: Backend API base URL.
    /// - Returns: Dictionary of highlight page URL to local folder name, or `nil` if none found.
    static func parseHighlights(_ page: String, apiBase: String) -> [String: String]? {
        guard let doc = try? SwiftSoup.parse(page) else { return nil }
        let highlightDivs = (try? doc.select("div[class^='highlight ']")) ?? Elements()
        guard !highlightDivs.isEmpty() else { return nil }

        var highlightLinks: [String] = []
        for div in highlightDivs.array() {
            guard let a = try? div.select("a").first(),
                  let href = try? a.attr("href")
            else { continue }
            let parts = href.split(separator: "/")
            let clearLink = "/" + parts.dropFirst(2).joined(separator: "/")
            highlightLinks.append(clearLink)
        }

        var highlightsArray: [String] = []
        var highlightsIdArray: [String] = []
        for url in highlightLinks {
            let id = (url as NSString).lastPathComponent
            highlightsIdArray.append(id)
            highlightsArray.append(apiBase + url)
        }

        let nameEls = (try? doc.select("div.highlight-description")) ?? Elements()
        var highlightsNamesArray: [String] = []
        for el in nameEls.array() {
            if let text = try? el.text() {
                highlightsNamesArray.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }

        var result: [String: String] = [:]
        for (idx, link) in highlightsArray.enumerated() {
            let name = idx < highlightsNamesArray.count ? highlightsNamesArray[idx] : "highlight"
            let id = idx < highlightsIdArray.count ? highlightsIdArray[idx] : ""
            result[link] = "\(name)_\(id)"
        }
        return result
    }
}
