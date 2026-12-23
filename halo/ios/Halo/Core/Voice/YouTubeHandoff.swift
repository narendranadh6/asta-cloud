import Foundation

/// "Play in Brave": Halo finds the song, then hands it to the Brave browser on the iPhone,
/// opened on YouTube. Brave's own settings (ad blocking, background audio) apply there.
/// Halo never fetches, streams or alters YouTube content itself; it only opens a link.

/// A request to play something on YouTube, heard or typed ("play Samajavaragamana on YouTube",
/// "open this in Brave", "Anirudh songs YouTube lo pettu").
public struct ExternalPlayRequest: Equatable, Sendable {
    public enum Subject: Equatable, Sendable {
        /// What to search for on YouTube.
        case query(String)
        /// "This song", "idi": the song playing in Halo now.
        case currentSong
        /// Asked for YouTube but named nothing ("open YouTube").
        case nothing
    }

    public var subject: Subject

    public init(subject: Subject) {
        self.subject = subject
    }

    /// Whole words that ask for YouTube or Brave. Telugu script words match with or without
    /// the joined postposition (యూట్యూబ్‌లో).
    static let targets: Set<String> = ["youtube", "brave", "yt", "యూట్యూబ్", "బ్రేవ్"]
    static let teluguTargetStems = ["యూట్యూబ్", "బ్రేవ్"]
    /// Words that only carry "play/open it there"; dropped from the search.
    static let fillers: Set<String> = [
        "halo", "hey", "ok", "okay", "hi", "hello", "please", "pls", "can", "could", "would", "you",
        "play", "open", "put", "start", "search", "find", "look", "up", "for", "me", "on", "in", "from",
        "with", "using", "via", "app", "browser", "the", "a", "song", "track", "video",
        "lo", "nundi", "nunchi", "pettu", "pettandi", "pettava", "vinipinchu", "chupinchu", "cheyyi",
        "ప్లే", "పెట్టు", "పెట్టండి", "వినిపించు", "లో", "చెయ్యి", "చేయి", "ఓపెన్", "పాట",
    ]
    /// Words that point at the song already playing.
    static let currentSongWords: Set<String> = [
        "this", "it", "current", "currently", "playing", "now", "same", "idi", "ee", "idhi", "ఇది", "ఈ",
    ]

    /// Reads a request for YouTube or Brave out of what was said; nil when it isn't one.
    public static func parse(_ text: String) -> ExternalPlayRequest? {
        let original = tokens(text, lowercased: false)
        let words = original.map { $0.lowercased() }
        guard words.contains(where: isTarget) else { return nil }
        // Keep the listener's own spelling for the search ("Butta Bomma").
        let rest = zip(original, words).filter { !isTarget($0.1) && !fillers.contains($0.1) }.map(\.0)
        if rest.isEmpty {
            // "Open this in Brave" leaves nothing once "this" is read as the current song.
            return ExternalPlayRequest(subject: words.contains(where: currentSongWords.contains)
                                       ? .currentSong : .nothing)
        }
        if rest.allSatisfy({ currentSongWords.contains($0.lowercased()) }) {
            return ExternalPlayRequest(subject: .currentSong)
        }
        return ExternalPlayRequest(subject: .query(rest.joined(separator: " ")))
    }

    static func isTarget(_ word: String) -> Bool {
        targets.contains(word) || teluguTargetStems.contains { word.unicodeScalars.starts(with: $0.unicodeScalars) }
    }

    static func tokens(_ text: String, lowercased: Bool = true) -> [String] {
        let separators = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: ",.!?;:\"“”‘’()"))
            .union(CharacterSet(charactersIn: "\u{200C}\u{200D}"))
        return (lowercased ? text.lowercased() : text)
            .components(separatedBy: separators)
            .filter { !$0.isEmpty }
    }
}

/// Where the song was opened.
public enum HandoffApp: String, Sendable, Equatable {
    case brave, youtube, browser

    public var name: String {
        switch self {
        case .brave: "Brave"
        case .youtube: "YouTube"
        case .browser: "your browser"
        }
    }
}

/// Opens links outside Halo. UIApplication on the iPhone, a recorder in tests.
@MainActor
public protocol ExternalOpener: AnyObject {
    /// Whether an app for this link is installed (needs the scheme in LSApplicationQueriesSchemes).
    func canOpen(_ url: URL) -> Bool
    func open(_ url: URL) async -> Bool
}

public enum YouTubeHandoff {
    /// A YouTube search for the song. Halo has no YouTube catalog, so it opens the results
    /// page and the listener picks the video.
    public static func searchURL(for query: String) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "m.youtube.com"
        components.path = "/results"
        components.queryItems = [URLQueryItem(name: "search_query", value: query)]
        return components.url!
    }

    /// Brave for iOS opens a web page from `brave://open-url?url=<encoded page>`.
    public static func braveURL(opening page: URL) -> URL {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = page.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return URL(string: "brave://open-url?url=\(encoded)")!
    }

    /// The YouTube app's own link for the same search (the fallback without Brave).
    public static func youtubeAppURL(for query: String) -> URL {
        var components = URLComponents()
        components.scheme = "youtube"
        components.host = "www.youtube.com"
        components.path = "/results"
        components.queryItems = [URLQueryItem(name: "search_query", value: query)]
        return components.url!
    }

    /// Brave first, then the YouTube app, then the web page in the default browser.
    public static func candidates(for query: String) -> [(HandoffApp, URL)] {
        let page = searchURL(for: query)
        return [(.brave, braveURL(opening: page)), (.youtube, youtubeAppURL(for: query)), (.browser, page)]
    }

    /// The search for a song in Halo: title and artist, without source tags like "(Audius Exclusive)".
    public static func query(for track: Track) -> String {
        var title = track.title
        for tag in ["(audius exclusive)", "[audius exclusive]", "(official audio)", "(free download)"] {
            if let range = title.range(of: tag, options: .caseInsensitive) { title.removeSubrange(range) }
        }
        title = title.trimmingCharacters(in: .whitespaces)
        let artist = track.artist.hasPrefix("@") ? String(track.artist.dropFirst()) : track.artist
        if artist.isEmpty || title.localizedCaseInsensitiveContains(artist) { return title }
        return "\(title) \(artist)"
    }

    /// Opens the search in the first app that can take it. Nil when nothing could open it.
    @MainActor
    public static func open(query: String, with opener: ExternalOpener) async -> HandoffApp? {
        for (app, url) in candidates(for: query) {
            // The web page always has somewhere to go; installed apps are checked first.
            guard app == .browser || opener.canOpen(url) else { continue }
            if await opener.open(url) { return app }
        }
        return nil
    }
}
