import Foundation

/// Where a notification came from, as precisely as its database record allows.
struct NotificationOrigin {
    /// Opens the exact conversation / message / email search. nil = just open the app or site.
    var link: URL?
    /// Website that sent it, for browser notifications.
    var site: String?
    /// Groups notifications from the same conversation.
    var thread: String?
    var isDirectMessage = false

    private static let superhumanExtension = "dcgcnpooblobhncpnddnhoendgbnglpn"

    init(bundleID: String, request: [String: Any]) {
        thread = request["thre"] as? String
        let identifier = request["iden"] as? String ?? ""
        let subtitle = (request["subt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        switch bundleID.lowercased() {
        case "com.tinyspeck.slackmacgap":
            let slack = Self.slack(identifier)
            link = slack?.url
            isDirectMessage = slack?.isDM ?? false
        case "com.apple.mobilesms":
            // Only Messages' own scheme: other apps' default links can do things like place a call.
            if let text = request["durl"] as? String, let url = URL(string: text), url.scheme == "messages" { link = url }
            isDirectMessage = true
        default:
            let origin = Self.browserOrigin(request["usda"] as? Data)
            if origin?.host == Self.superhumanExtension {
                site = "mail.superhuman.com"
                link = identifier.contains("-EMAIL-") ? Self.superhumanSearch(subject: subtitle) : nil
                if identifier.contains("-EMAIL-") { thread = subtitle.map { "email:" + Self.baseSubject($0) } }
            } else if let origin, origin.scheme == "https" {
                site = origin.host
            } else if let subtitle, Self.isDomain(subtitle) {
                // Whole subtitle only: a domain mentioned inside someone's text isn't the sender.
                site = subtitle.lowercased()
            }
        }
    }

    /// Slack IDs look like team|app|channel|timestamp, plus a second timestamp for thread replies.
    static func slack(_ identifier: String) -> (url: URL, isDM: Bool)? {
        let parts = identifier.split(separator: "|").map(String.init)
        guard parts.count >= 4,
              parts[0].range(of: "^[TE][A-Z0-9]+$", options: .regularExpression) != nil,
              parts[2].range(of: "^[CDG][A-Z0-9]+$", options: .regularExpression) != nil else { return nil }
        let stamps = parts[3...].filter { $0.range(of: #"^\d{10}\.\d{6}$"#, options: .regularExpression) != nil }.sorted()
        var components = URLComponents()
        components.scheme = "slack"
        components.host = "channel"
        components.queryItems = [URLQueryItem(name: "team", value: parts[0]), URLQueryItem(name: "id", value: parts[2])]
        // A reply is always newer than the message that started its thread.
        if let message = stamps.last { components.queryItems?.append(URLQueryItem(name: "message", value: message)) }
        if let parent = stamps.first, stamps.count > 1, parent != stamps.last {
            components.queryItems?.append(URLQueryItem(name: "thread_ts", value: parent))
        }
        return components.url.map { ($0, parts[2].hasPrefix("D")) }
    }

    /// Superhuman notifications carry a message ID but neither the conversation ID nor the account,
    /// so search for the subject instead.
    static func superhumanSearch(subject: String?) -> URL? {
        guard let subject else { return nil }
        let clean = baseSubject(subject).replacingOccurrences(of: "\"", with: " ")
        guard !clean.isEmpty else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        guard let query = "subject:\"\(clean)\"".addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "https://mail.superhuman.com/search/" + query)
    }

    static func baseSubject(_ subject: String) -> String {
        subject.replacingOccurrences(of: #"^(\s*(re|fwd?|aw)\s*:\s*)+"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func browserOrigin(_ data: Data?) -> URL? {
        guard let data,
              let info = try? NSKeyedUnarchiver.unarchivedObject(
                ofClasses: [NSDictionary.self, NSString.self, NSNumber.self, NSArray.self, NSData.self, NSDate.self, NSURL.self, NSNull.self],
                from: data) as? [String: Any],
              let origin = info["notificationOrigin"] as? String else { return nil }
        return URL(string: origin)
    }

    private static func isDomain(_ text: String) -> Bool {
        text.range(of: #"^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
