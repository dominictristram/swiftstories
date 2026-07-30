import Foundation

/// Downloads story and highlight media files to disk.
final class MediaDownloader {
    private let session: URLSession
    private let api: String
    private let storiesPath: String
    private let highlightsPath: String

    init(session: URLSession, api: String, storiesPath: String, highlightsPath: String) {
        self.session = session
        self.api = api
        self.storiesPath = storiesPath
        self.highlightsPath = highlightsPath
    }

    // MARK: - Stories

    /// Downloads all discovered story items to disk.
    /// - Parameter storiesPool: Story media URLs annotated with video metadata.
    func downloadStories(_ storiesPool: [(url: String, isVideo: Bool)]) {
        func dedupeStories(_ items: [(url: String, isVideo: Bool)]) -> [(url: String, isVideo: Bool)] {
            var deduped: [(url: String, isVideo: Bool)] = []
            var indexByKey: [String: Int] = [:]
            for item in items where !item.url.isEmpty {
                let key = canonicalStoryKey(for: item.url)
                if let existingIdx = indexByKey[key] {
                    let existing = deduped[existingIdx]
                    let existingIsImgURL = existing.url.contains("/img")
                    let incomingIsVideoURL = item.url.contains("/video")
                    if (item.isVideo && !existing.isVideo) || (incomingIsVideoURL && existingIsImgURL) {
                        deduped[existingIdx] = (item.url, true)
                    }
                    continue
                }
                indexByKey[key] = deduped.count
                deduped.append(item)
            }
            return deduped
        }

        let uniqueStories = dedupeStories(storiesPool)
        let total = uniqueStories.count

        func upgradedVideoURL(from raw: String) -> String? {
            var upgraded = raw
            var changed = false
            for suffix in ["", "2", "3", "4", "5", "6"] {
                let imgToken = "/img\(suffix).php"
                let videoToken = "/video\(suffix).php"
                if upgraded.contains(imgToken) {
                    upgraded = upgraded.replacingOccurrences(of: imgToken, with: videoToken)
                    changed = true
                }
            }
            return changed ? upgraded : nil
        }

        func mediaRequest(for url: URL) -> URLRequest {
            var request = URLRequest(url: url)
            for (key, value) in browserHeaders {
                request.setValue(value, forHTTPHeaderField: key)
            }
            request.setValue(api + "/", forHTTPHeaderField: "Referer")
            request.setValue("*/*", forHTTPHeaderField: "Accept")
            return request
        }

        var downloadedCount = 0
        var existingCount = 0
        for (i, item) in uniqueStories.enumerated() {
            print("\r[*] Downloading stories [\(i + 1)/\(total)]", terminator: "")
            fflush(stdout)
            var data: Data?
            var response: URLResponse?
            if let videoURL = upgradedVideoURL(from: item.url), let url = URL(string: videoURL), videoURL != item.url {
                    if let result = try? session.synchronousData(from: mediaRequest(for: url)),
                       let http = result.1 as? HTTPURLResponse,
                       let ct = http.value(forHTTPHeaderField: "Content-Type"),
                       ct.contains("video") || ct.contains("mp4") {
                        data = result.0
                        response = result.1
                    }
            }
            if data == nil, let url = URL(string: item.url) {
                do {
                    let result = try session.synchronousData(from: mediaRequest(for: url))
                    if let http = result.1 as? HTTPURLResponse,
                       !(200 ... 299).contains(http.statusCode) {
                        print("")
                        ANSI.printRed("[!] Failed to download story \(i + 1): HTTP \(http.statusCode)")
                    } else {
                        data = result.0
                        response = result.1
                    }
                } catch {
                    print("")
                    ANSI.printRed("[!] Failed to download story \(i + 1): \(error.localizedDescription)")
                }
            } else if data == nil {
                print("")
                ANSI.printRed("[!] Invalid media URL for story \(i + 1): \(item.url)")
            }
            guard let data else {
                print("")
                ANSI.printRed("[!] Skipping story: \(item.url)")
                continue
            }
            let ext: String
            if let http = response as? HTTPURLResponse,
               let ct = http.value(forHTTPHeaderField: "Content-Type"),
               ct.contains("video") || ct.contains("mp4") {
                ext = "mp4"
            } else if item.isVideo {
                ext = "mp4"
            } else {
                ext = "jpg"
            }
            let filename = String(format: "story_%03d.%@", i + 1, ext)
            let destPath = (storiesPath as NSString).appendingPathComponent(filename)
            guard Self.validate(destinationPath: destPath) else {
                existingCount += 1
                continue
            }
            do {
                try data.write(to: URL(fileURLWithPath: destPath))
                downloadedCount += 1
            } catch {
                print("")
                ANSI.printRed("[!] Failed to write \(filename): \(error.localizedDescription)")
            }
        }
        print("")
        var summary = "[*] Downloaded \(downloadedCount)/\(total) stories to \(storiesPath)"
        if existingCount > 0 {
            summary += " (\(existingCount) already existed)"
        }
        print(summary)
    }

    // MARK: - Highlights

    /// Downloads all media for a single highlight group.
    /// - Parameters:
    ///   - group: Highlight page URL.
    ///   - name: Folder name for this highlight.
    ///   - start: 1-based index of this highlight in the total list.
    ///   - end: Total number of highlights being downloaded.
    func downloadHighlights(group: String, name: String, start: Int, end: Int) {
        guard let url = URL(string: group) else {
            ANSI.printRed("[!] Invalid highlight URL: \(group)")
            return
        }
        let pageResponse: (Data, URLResponse)
        do {
            pageResponse = try session.synchronousData(from: url)
        } catch {
            ANSI.printRed("[!] Failed to fetch highlight page: \(error.localizedDescription)")
            return
        }
        if let http = pageResponse.1 as? HTTPURLResponse,
           !(200 ... 299).contains(http.statusCode) {
            ANSI.printRed("[!] Failed to fetch highlight page: HTTP \(http.statusCode)")
            return
        }
        let data = pageResponse.0
        guard let html = String(data: data, encoding: .utf8) else {
            ANSI.printRed("[!] Failed to decode highlight page: \(group)")
            return
        }

        let highlightDir = (highlightsPath as NSString).appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(atPath: highlightDir, withIntermediateDirectories: true)
        } catch {
            ANSI.printRed("[!] Failed to create directory \(highlightDir): \(error.localizedDescription)")
            return
        }

        let links = StoryParser.parseContent(html, apiBase: api)
        let total = links.count
        for (i, link) in links.enumerated() {
            print("\r[*] Downloading highlight \(start) of \(end) [\(i + 1)/\(total)]", terminator: "")
            fflush(stdout)
            guard let mediaURL = URL(string: link) else {
                ANSI.printRed("\n[!] Invalid highlight media URL: \(link)")
                continue
            }
            let mediaResponse: (Data, URLResponse)
            do {
                mediaResponse = try session.synchronousData(from: mediaURL)
            } catch {
                ANSI.printRed("\n[!] Failed to download highlight item \(i + 1): \(error.localizedDescription)")
                continue
            }
            if let http = mediaResponse.1 as? HTTPURLResponse,
               !(200 ... 299).contains(http.statusCode) {
                ANSI.printRed("\n[!] Failed to download highlight item \(i + 1): HTTP \(http.statusCode)")
                continue
            }
            let (data, response) = mediaResponse
            let filename = Self.filename(for: link, index: i, response: response)
            let destPath = (highlightDir as NSString).appendingPathComponent(filename)
            guard Self.validate(destinationPath: destPath) else { continue }
            do {
                try data.write(to: URL(fileURLWithPath: destPath))
            } catch {
                ANSI.printRed("\n[!] Failed to write \(filename): \(error.localizedDescription)")
            }
        }
        print("")
    }

    // MARK: - Utilities

    /// Computes a local filename for a downloaded media item.
    /// - Parameters:
    ///   - link: Original media link.
    ///   - index: Zero-based position in the current download list.
    ///   - response: HTTP response used to infer content type.
    /// - Returns: Filename with extension.
    static func filename(for link: String, index: Int, response: URLResponse?) -> String {
        let pathComponent = (link as NSString).lastPathComponent
        if pathComponent.contains("."), !pathComponent.hasPrefix("img.") {
            return pathComponent
        }
        let ext: String
        if let http = response as? HTTPURLResponse,
           let contentType = http.value(forHTTPHeaderField: "Content-Type") {
            if contentType.contains("video") || contentType.contains("mp4") { ext = "mp4" }
            else if contentType.contains("image") { ext = "jpg" }
            else { ext = "jpg" }
        } else {
            ext = "jpg"
        }
        return String(format: "story_%03d.%@", index + 1, ext)
    }

    /// Checks whether a file already exists at the given path.
    /// - Parameter path: Full destination path to check.
    /// - Returns: `true` if no file exists at that path.
    static func validate(destinationPath path: String) -> Bool {
        !FileManager.default.fileExists(atPath: path)
    }
}
