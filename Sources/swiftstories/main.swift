//
//  swiftstories
//  Written by Dominic Tristram
//  Released under the GNU General Public License v3.0 (GPL-3.0)
//  https://www.gnu.org/licenses/gpl-3.0.en.html
//

import ArgumentParser
import Foundation

// MARK: - Console Output

/// Provides compatibility helpers for color-coded terminal messages.
enum ANSI {
    /// Writes an error to standard error.
    /// - Parameter msg: Message text to print.
    static func printRed(_ msg: String) { Console.error(msg) }
    /// Writes a warning to standard error.
    /// - Parameter msg: Message text to print.
    static func printYellow(_ msg: String) { Console.warning(msg) }
    /// Writes a success message to standard output.
    /// - Parameter msg: Message text to print.
    static func printGreen(_ msg: String) { Console.success(msg) }
}

// MARK: - SSL Bypass Delegate

/// Accepts server-trust challenges without certificate validation.
///
/// This is used to tolerate backend certificate issues from mirror providers.
final class InsecureDelegate: NSObject, URLSessionDelegate {
    /// Handles TLS authentication challenges by trusting the provided server certificate.
    /// - Parameters:
    ///   - session: URL session issuing the challenge.
    ///   - challenge: Authentication challenge details.
    ///   - completionHandler: Callback for challenge disposition and optional credential.
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = challenge.protectionSpace.serverTrust
        else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: serverTrust))
    }
}

// MARK: - Directories

/// Computes and manages destination directories for downloaded media.
struct Directories {
    /// Instagram username for this download run.
    let username: String
    /// Root output path (defaults to `users`).
    let rootPath: String
    /// Path for this user under the root output path.
    let userPath: String
    /// Path where highlight folders are created.
    let highlightsPath: String
    /// Path where stories are saved.
    let storiesPath: String

    /// Creates directory paths for a user.
    /// - Parameters:
    ///   - username: Instagram username being processed.
    ///   - output: Optional custom output directory.
    init(username: String, output: String?) {
        self.username = username
        rootPath = output ?? "users"
        userPath = (rootPath as NSString).appendingPathComponent(username)
        highlightsPath = (userPath as NSString).appendingPathComponent("highlights")

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy/MM/dd"
        let datePath = formatter.string(from: Date())
        let storiesBase = (userPath as NSString).appendingPathComponent("stories")
        storiesPath = (storiesBase as NSString).appendingPathComponent(datePath)
    }

    /// Ensures required output directories exist.
    /// - Parameters:
    ///   - stories: Whether to create the stories directory.
    ///   - highlights: Whether to create the highlights directory.
    func create(stories: Bool, highlights: Bool) {
        let fm = FileManager.default
        func ensureDir(_ path: String) {
            if !fm.fileExists(atPath: path) {
                do {
                    try fm.createDirectory(atPath: path, withIntermediateDirectories: true)
                } catch {
                    ANSI.printRed("[!] Failed to create directory \(path): \(error.localizedDescription)")
                }
            }
        }
        ensureDir(rootPath)
        ensureDir(userPath)
        if stories { ensureDir(storiesPath) }
        if highlights { ensureDir(highlightsPath) }
    }

    /// Removes the stories directory when it exists but contains no files.
    func removeEmptyStoriesDir() {
        let fm = FileManager.default
        let absPath = (storiesPath as NSString).standardizingPath
        guard let contents = try? fm.contentsOfDirectory(atPath: absPath), contents.isEmpty else { return }
        do {
            try fm.removeItem(atPath: absPath)
        } catch {
            ANSI.printRed("[!] Failed to remove empty stories directory: \(error.localizedDescription)")
        }
    }
}

// MARK: - Content

/// Encapsulates backend parsing and media download operations for one user.
final class Content {
    /// Instagram username being fetched.
    let username: String
    /// Base URL for the configured backend API.
    let api: String
    /// Default user stories link for non-WebView backends.
    var userLink: String { "\(api)/stories/\(username)" }
    /// HTML payload for the user page.
    let rootPage: String
    /// Derived output directories for this user.
    let directories: Directories
    /// URL session used for all network requests.
    private let session: URLSession

    /// Creates content helpers for one user.
    /// - Parameters:
    ///   - username: Instagram username.
    ///   - rootPage: Initial HTML page content.
    ///   - api: Backend API base URL.
    ///   - output: Optional output root path.
    ///   - session: URL session to use for requests.
    init(username: String, rootPage: String, api: String, output: String?, session: URLSession) {
        self.username = username
        self.rootPage = rootPage
        self.api = api
        self.directories = Directories(username: username, output: output)
        self.session = session
    }

    var userPath: String { directories.userPath }
    var storiesPath: String { directories.storiesPath }
    var highlightsPath: String { directories.highlightsPath }

    /// Validates whether the target account appears to exist and be public.
    /// - Returns: `true` when account status allows downloading; otherwise `false`.
    func exists() -> Bool {
        if rootPage.contains("This username doesn't exist. Please try with another one.") {
            let igURL = "https://www.instagram.com/\(username)"
            if let url = URL(string: igURL),
               let (_, response) = try? session.synchronousData(from: url),
               let http = response as? HTTPURLResponse, http.statusCode == 404 {
                ANSI.printRed("[!] User '\(username)' does not exist")
            } else {
                ANSI.printRed("[!] Server error. Please try again later")
            }
            return false
        }
        if rootPage.contains("This user has a private account. Please try with another one.") {
            ANSI.printYellow("[!] Account '\(username)' is private")
            return false
        }
        if !api.contains("insta-stories-viewer"), rootPage.contains("This account is private") {
            ANSI.printYellow("[!] Account '\(username)' is private")
            return false
        }
        return true
    }

    /// Extracts story media URLs from the initial page.
    /// - Returns: A list of media URLs, or `nil` when no stories are available.
    func getStories() -> [String]? {
        if rootPage.contains("No stories available. Please try again later.") {
            ANSI.printYellow("\n[!] Whoops! \(username) did not post any recent stories")
            return nil
        }
        if rootPage.contains("There has been an error. Please try again later.") {
            ANSI.printRed("\n[!] Server error while fetching stories for '\(username)'. Please try again later")
            return nil
        }
        print("\n[*] Getting \(username) stories")
        return StoryParser.parseContent(rootPage, apiBase: api)
    }

    /// Downloads all discovered story items to disk.
    /// - Parameter storiesPool: Story media URLs annotated with video metadata.
    func downloadStories(_ storiesPool: [(url: String, isVideo: Bool)]) {
        MediaDownloader(session: session, api: api, storiesPath: storiesPath, highlightsPath: highlightsPath)
            .downloadStories(storiesPool)
    }

    /// Extracts highlight group links and display names from the page HTML.
    /// - Returns: Dictionary of highlight page URL to local folder name, or `nil` if none found.
    func getHighlights() -> [String: String]? {
        guard let result = StoryParser.parseHighlights(rootPage, apiBase: api) else {
            ANSI.printYellow("\n[!] Whoops! \(username) does not appear to have any highlights")
            return nil
        }
        print("\n[*] Getting \(username) highlights")
        return result
    }

    /// Downloads all media for a single highlight group.
    /// - Parameters:
    ///   - group: Highlight page URL.
    ///   - name: Folder name for this highlight.
    ///   - start: 1-based index of this highlight in the total list.
    ///   - end: Total number of highlights being downloaded.
    func downloadHighlights(group: String, name: String, start: Int, end: Int) {
        MediaDownloader(session: session, api: api, storiesPath: storiesPath, highlightsPath: highlightsPath)
            .downloadHighlights(group: group, name: name, start: start, end: end)
    }
}

// MARK: - HTTP Helpers

/// Provides blocking wrappers around URLSession request APIs.
extension URLSession {
    /// Performs a blocking HTTP request for a URL using default browser headers.
    /// - Parameter url: Target URL.
    /// - Returns: Response data and URL response.
    /// - Throws: Request or transport errors.
    func synchronousData(from url: URL) throws -> (Data, URLResponse) {
        var request = URLRequest(url: url)
        for (key, value) in browserHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return try synchronousData(from: request)
    }

    /// Performs a blocking HTTP request for a URLRequest.
    /// - Parameter request: Fully configured request.
    /// - Returns: Response data and URL response.
    /// - Throws: Request or transport errors.
    func synchronousData(from request: URLRequest) throws -> (Data, URLResponse) {
        var result: (Data, URLResponse)?
        var requestError: Error?
        let sem = DispatchSemaphore(value: 0)
        let task = dataTask(with: request) { data, response, error in
            if let data, let response {
                result = (data, response)
            } else {
                requestError = error ?? URLError(.unknown)
            }
            sem.signal()
        }
        task.resume()
        sem.wait()
        if let error = requestError { throw error }
        guard let r = result else { throw URLError(.unknown) }
        return r
    }
}

// MARK: - CLI

/// Command-line entrypoint and argument parsing for `swiftstories`.
struct SwiftstoriesCommand: ParsableCommand {
    /// CLI metadata shown in generated help output.
    static let configuration = CommandConfiguration(
        commandName: "swiftstories",
        abstract: "Download Instagram stories or highlights anonymously"
    )

    /// One or more Instagram usernames to process.
    @Option(name: [.short, .long], parsing: .singleValue, help: "Instagram username(s)")
    var users: [String] = []

    /// Enables story download workflow.
    @Flag(name: [.short, .long], help: "Download stories")
    var stories: Bool = false

    /// Enables highlight download workflow.
    @Flag(name: [.long, .customShort("H")], help: "Download highlights")
    var highlights: Bool = false

    /// Custom root output directory.
    @Option(name: [.short, .long], help: "Directory for data storage")
    var output: String?

    /// Backend API base URL.
    @Option(name: .long, help: "Backend API base URL")
    var api: String = "https://insta-stories-viewer.com"

    /// Writes fetched HTML to `/tmp/swiftstories_debug.html`.
    @Flag(name: .long, help: "Save page HTML to /tmp/swiftstories_debug.html for debugging")
    var debug: Bool = false

    /// Validates required CLI arguments before command execution.
    /// - Throws: `ValidationError` when required options are missing.
    mutating func validate() throws {
        guard !users.isEmpty else {
            throw ValidationError("At least one username is required. Use -u or --users.")
        }
        guard stories || highlights else {
            throw ValidationError("At least one of --stories or --highlights is required.")
        }
    }

    /// Runs the full download workflow for all requested users.
    /// - Throws: Propagates command-level failures surfaced by ArgumentParser.
    func run() throws {
        let delegate = InsecureDelegate()
        let config = URLSessionConfiguration.default
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let apiBase = api.hasSuffix("/") ? String(api.dropLast()) : api

        for user in users {
            let link: String
            if apiBase.contains("insta-stories-viewer") {
                link = "\(apiBase)/\(user)/"
            } else {
                link = "\(apiBase)/stories/\(user)"
            }
            guard let url = URL(string: link) else {
                ANSI.printRed("[!] Invalid backend URL for '\(user)': \(link)")
                continue
            }

            let rootPage: String
            var storyItems: [(url: String, isVideo: Bool)]

            print("\n[*] Loading \(user)…", terminator: "")
            fflush(stdout)
            do {
                var request = URLRequest(url: url)
                request.setValue(browserHeaders["User-Agent"], forHTTPHeaderField: "User-Agent")
                request.setValue(browserHeaders["Accept"], forHTTPHeaderField: "Accept")
                request.setValue(browserHeaders["Accept-Language"], forHTTPHeaderField: "Accept-Language")
                request.setValue(apiBase + "/", forHTTPHeaderField: "Referer")
                let (data, response) = try session.synchronousData(from: request)
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    ANSI.printRed("[!] Failed to fetch page for '\(user)': HTTP \(http.statusCode)")
                    continue
                }
                guard let text = String(data: data, encoding: .utf8) else {
                    ANSI.printRed("[!] Failed to fetch page for '\(user)': Could not decode response")
                    continue
                }
                rootPage = text
                if apiBase.contains("insta-stories-viewer") {
                    storyItems = StoryParser.parseViewerStoryItems(text)
                    if storyItems.isEmpty {
                        let socketResult = SocketStoryFetcher.fetchItems(
                            rootPage: text,
                            username: user,
                            apiBase: apiBase,
                            session: session,
                            debug: debug
                        )
                        storyItems = socketResult.items
                        if let failure = socketResult.failureDescription {
                            ANSI.printRed("[!] Failed to fetch stories for '\(user)': \(failure)")
                        }
                    }
                } else {
                    storyItems = []
                }
                if debug, !rootPage.isEmpty {
                    try? rootPage.write(toFile: "/tmp/swiftstories_debug.html", atomically: true, encoding: .utf8)
                    print(" [debug: saved HTML to /tmp/swiftstories_debug.html]")
                    if apiBase.contains("insta-stories-viewer") {
                        print(" [debug: extracted \(storyItems.count) story item(s)]")
                        for (idx, item) in storyItems.enumerated() {
                            print(" [debug] \(idx + 1). \(item.isVideo ? "video" : "image") \(item.url)")
                        }
                    }
                }
                print(" done")
            } catch {
                ANSI.printRed("[!] Failed to fetch page for '\(user)': \(error.localizedDescription)")
                continue
            }

            let userContent = Content(username: user, rootPage: rootPage, api: apiBase, output: output, session: session)
            guard userContent.exists() else { continue }

            let dirs = Directories(username: user, output: output)

            if stories {
                let storiesPool: [(url: String, isVideo: Bool)]
                if apiBase.contains("insta-stories-viewer") {
                    if !storyItems.isEmpty {
                        storiesPool = storyItems
                    } else if let pool = userContent.getStories() {
                        storiesPool = pool.map { ($0, false) }
                    } else {
                        storiesPool = []
                    }
                } else if let pool = userContent.getStories() {
                    storiesPool = pool.map { ($0, false) }
                } else {
                    storiesPool = []
                }
                if !storiesPool.isEmpty {
                    dirs.create(stories: true, highlights: false)
                    userContent.downloadStories(storiesPool)
                    dirs.removeEmptyStoriesDir()
                } else {
                    ANSI.printYellow("\n[!] No stories found for '\(user)'")
                }
            }

            if highlights {
                if let highlightsPool = userContent.getHighlights(), !highlightsPool.isEmpty {
                    dirs.create(stories: false, highlights: true)
                    let end = highlightsPool.count
                    for (idx, (group, name)) in highlightsPool.enumerated() {
                        userContent.downloadHighlights(group: group, name: name, start: idx + 1, end: end)
                    }
                }
            }
        }

        if Console.hasReportedError {
            ANSI.printRed("\n[!] Finished with errors. Check the messages above and retry failed downloads.")
            throw ExitCode.failure
        }
        ANSI.printGreen("\n[*] All tasks completed successfully\n")
    }
}

SwiftstoriesCommand.main()
