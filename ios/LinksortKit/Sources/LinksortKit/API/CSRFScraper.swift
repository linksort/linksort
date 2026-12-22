import Foundation

/// Fetches the anonymous CSRF token embedded in every Linksort web page as
/// `<meta name="csrf" content="...">`. Needed for the unauthenticated write
/// routes (`POST /api/users`, `POST /api/users/forgot-password`). Valid for 24h.
public enum CSRFScraper {
    /// Extracts the token from an HTML document. Exposed for testing.
    public static func extractToken(fromHTML html: String) -> String? {
        let patterns = [
            #"<meta\s+name=["']csrf["']\s+content=["']([^"']+)["']"#,
            #"<meta\s+content=["']([^"']+)["']\s+name=["']csrf["']"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(html.startIndex..<html.endIndex, in: html)
            if let match = regex.firstMatch(in: html, options: [], range: range),
               match.numberOfRanges > 1,
               let r = Range(match.range(at: 1), in: html) {
                let token = String(html[r])
                if !token.isEmpty, token != "//CSRF//" { return token }
            }
        }
        return nil
    }

    public static func fetchAnonymousToken(baseURL: URL, session: URLSession) async throws -> String {
        for path in ["/sign-up", "/sign-in"] {
            var req = URLRequest(url: baseURL.appendingPathComponent(path))
            req.setValue("text/html", forHTTPHeaderField: "Accept")
            // Do not send any session cookie: we want the *anonymous* token.
            req.httpShouldHandleCookies = false
            req.timeoutInterval = 30
            do {
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse, http.statusCode < 400 else { continue }
                if let html = String(data: data, encoding: .utf8), let token = extractToken(fromHTML: html) {
                    return token
                }
            } catch let urlError as URLError where urlError.code == .cancelled {
                throw APIError.cancelled
            } catch {
                throw APIError.network(error.localizedDescription)
            }
        }
        throw APIError.unknown("Could not obtain a security token from the server. Please try again.")
    }
}
