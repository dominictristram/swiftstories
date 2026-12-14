import Foundation

/// Fetches story data from ``insta-stories-viewer`` via its Socket.IO channel.
enum SocketStoryFetcher {
    /// Result of a backend story search.
    struct FetchResult {
        let items: [(url: String, isVideo: Bool)]
        let failureDescription: String?
    }

    private struct ViewerSocketToken: Decodable {
        let token: String
    }

    private static func tokenRetryDelay(after response: HTTPURLResponse) -> TimeInterval {
        let minimumDelay: TimeInterval = 60
        guard let retryAfter = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        else { return minimumDelay }

        if let seconds = TimeInterval(retryAfter), seconds.isFinite {
            return max(minimumDelay, seconds)
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let retryDate = formatter.date(from: retryAfter) else { return minimumDelay }
        return max(minimumDelay, retryDate.timeIntervalSinceNow)
    }

    /// Fetches live story reels for ``insta-stories-viewer`` via its Socket.IO channel.
    /// - Parameters:
    ///   - rootPage: Initial profile HTML used to read runtime constants.
    ///   - username: Instagram username.
    ///   - apiBase: Backend base URL.
    ///   - session: URL session used for HTTP and WebSocket requests.
    ///   - debug: Enables debug logging.
    /// - Returns: Story items with concrete media URLs and an optional backend failure.
    static func fetchItems(rootPage: String, username: String, apiBase: String, session: URLSession, debug: Bool) -> FetchResult {
        func firstMatch(_ pattern: String, in text: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            let range = NSRange(text.startIndex..., in: text)
            guard let m = regex.firstMatch(in: text, range: range),
                  let r = Range(m.range(at: 1), in: text)
            else { return nil }
            return String(text[r])
        }

        func encodeURIComponent(_ input: String) -> String {
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-_.!~*'()")
            return input.addingPercentEncoding(withAllowedCharacters: allowed) ?? input
        }

        let imgPath = firstMatch(#"var\s+IMG_PATH\s*=\s*'([^']+)'"#, in: rootPage) ?? "https://cdn.insta-stories-viewer.com/img.php?url="
        let imgPathR = firstMatch(#"var\s+IMG_PATH_R\s*=\s*'([^']+)'"#, in: rootPage) ?? imgPath
        let userNeedsUpdate = firstMatch(#"var\s+USER_NEED_UPDATE\s*=\s*(true|false)"#, in: rootPage)?.lowercased() == "true"

        let referer = "\(apiBase)/\(username)/"
        guard let connectURL = URL(string: "\(apiBase)/connect/") else {
            return FetchResult(items: [], failureDescription: "Invalid backend connection URL")
        }

        do {
            var connectRequest = URLRequest(url: connectURL)
            connectRequest.setValue(browserHeaders["User-Agent"], forHTTPHeaderField: "User-Agent")
            connectRequest.setValue(browserHeaders["Accept"], forHTTPHeaderField: "Accept")
            connectRequest.setValue(browserHeaders["Accept-Language"], forHTTPHeaderField: "Accept-Language")
            connectRequest.setValue(referer, forHTTPHeaderField: "Referer")
            var (tokenData, tokenHTTPResponse) = try session.synchronousData(from: connectRequest)
            if let response = tokenHTTPResponse as? HTTPURLResponse, response.statusCode == 429 {
                let requestedDelay = tokenRetryDelay(after: response)
                let delay = min(requestedDelay, 300)
                let maxRetries = requestedDelay > 300 ? 2 : 1
                for attempt in 1...maxRetries {
                    print("\n[*] Story backend rate limited the token request. Retrying in \(Int(delay.rounded(.up))) seconds.")
                    Thread.sleep(forTimeInterval: delay)
                    do {
                        (tokenData, tokenHTTPResponse) = try session.synchronousData(from: connectRequest)
                    } catch where attempt < maxRetries {
                        continue
                    }
                    if let response = tokenHTTPResponse as? HTTPURLResponse,
                       (200..<300).contains(response.statusCode) {
                        break
                    }
                }
            }
            if let response = tokenHTTPResponse as? HTTPURLResponse,
               !(200..<300).contains(response.statusCode) {
                let reason = response.statusCode == 429 ? " (rate limited)" : ""
                return FetchResult(items: [], failureDescription: "Backend token request failed: HTTP \(response.statusCode)\(reason)")
            }
            let tokenResponse = try JSONDecoder().decode(ViewerSocketToken.self, from: tokenData)
            let token = tokenResponse.token

            guard let wsURL = URL(string: "\(apiBase)/socket.io/?EIO=4&transport=websocket") else {
                return FetchResult(items: [], failureDescription: "Invalid backend WebSocket URL")
            }
            var wsRequest = URLRequest(url: wsURL)
            wsRequest.setValue(browserHeaders["User-Agent"], forHTTPHeaderField: "User-Agent")
            wsRequest.setValue(browserHeaders["Accept"], forHTTPHeaderField: "Accept")
            wsRequest.setValue(browserHeaders["Accept-Language"], forHTTPHeaderField: "Accept-Language")
            wsRequest.setValue(referer, forHTTPHeaderField: "Referer")
            if let host = URL(string: apiBase)?.host {
                wsRequest.setValue("https://\(host)", forHTTPHeaderField: "Origin")
            }

            let ws = session.webSocketTask(with: wsRequest)
            ws.resume()

            let doneSem = DispatchSemaphore(value: 0)
            var foundItems: [(url: String, isVideo: Bool)] = []
            var backendFailure: String?
            var hasSentSearch = false
            var isDone = false
            let stateLock = NSLock()

            func finish() {
                stateLock.lock()
                defer { stateLock.unlock() }
                if isDone { return }
                isDone = true
                doneSem.signal()
            }

            func send(_ text: String) {
                ws.send(.string(text)) { _ in }
            }

            func consumeSearchResultFrame(_ text: String) -> (items: [(url: String, isVideo: Bool)], failure: String?)? {
                guard text.hasPrefix("42"), text.count > 2 else { return nil }
                let payloadText = String(text.dropFirst(2))
                guard let payloadData = payloadText.data(using: .utf8),
                      let payload = try? JSONSerialization.jsonObject(with: payloadData) as? [Any],
                      payload.count >= 2,
                      let event = payload[0] as? String,
                      event == "searchResult",
                      let body = payload[1] as? [String: Any],
                      let data = body["data"] as? [String: Any]
                else { return nil }

                if (data["status"] as? String) == "error" {
                    let code = data["code"].map { String(describing: $0) } ?? "unknown"
                    return ([], "Backend story retrieval failed (code \(code))")
                }

                guard let user = data["user"] as? [String: Any] else {
                    return ([], "Backend returned an invalid story response")
                }
                let reels = user["reels"] as? [[String: Any]] ?? []

                let serverCode = data["serverCode"] as? Int ?? 0
                let basePath = [2].contains(serverCode) ? imgPathR : imgPath
                var result: [(url: String, isVideo: Bool)] = []

                for reel in reels {
                    let isVideo = (reel["is_video"] as? Bool) == true
                    let rawVideoURL = (reel["video_url"] as? String) ?? ""
                    let rawImageURL = (reel["display_url"] as? String) ?? ""
                    let raw = (isVideo && !rawVideoURL.isEmpty) ? rawVideoURL : rawImageURL
                    guard !raw.isEmpty else { continue }
                    let fullURL = basePath + encodeURIComponent(raw)
                    result.append((fullURL, isVideo))
                }
                return (result, nil)
            }

            func receiveLoop(_ depth: Int = 0) {
                if depth > 200 {
                    finish()
                    return
                }
                ws.receive { result in
                    switch result {
                    case .failure(let error):
                        backendFailure = "Backend WebSocket failed: \(error.localizedDescription)"
                        finish()
                    case .success(let message):
                        let text: String
                        switch message {
                        case .string(let s): text = s
                        case .data(let d): text = String(data: d, encoding: .utf8) ?? ""
                        @unknown default: text = ""
                        }

                        if text.hasPrefix("0{") {
                            send("40")
                            receiveLoop(depth + 1)
                            return
                        }

                        if text.hasPrefix("40"), !hasSentSearch {
                            hasSentSearch = true
                            let ts = Int(Date().timeIntervalSince1970 * 1000)
                            let payload = #"{"username":"\#(username)","date":\#(ts),"token":"\#(token)","serverType":"stories"}"#
                            if userNeedsUpdate {
                                send(#"42["search",\#(payload)]"#)
                            } else {
                                send(#"42["fakeSearch",\#(payload)]"#)
                            }
                            receiveLoop(depth + 1)
                            return
                        }

                        if text == "2" {
                            send("3")
                            receiveLoop(depth + 1)
                            return
                        }

                        if let parsed = consumeSearchResultFrame(text) {
                            foundItems = parsed.items
                            backendFailure = parsed.failure
                            finish()
                            return
                        }

                        receiveLoop(depth + 1)
                    }
                }
            }

            receiveLoop()
            if doneSem.wait(timeout: .now() + 25) == .timedOut {
                backendFailure = "Backend story request timed out"
            }
            ws.cancel(with: .normalClosure, reason: nil)

            if debug {
                print(" [debug: socket extracted \(foundItems.count) story item(s)]")
            }
            return FetchResult(items: foundItems, failureDescription: backendFailure)
        } catch {
            if debug {
                print(" [debug: socket extraction failed: \(error.localizedDescription)]")
            }
            return FetchResult(items: [], failureDescription: error.localizedDescription)
        }
    }
}
