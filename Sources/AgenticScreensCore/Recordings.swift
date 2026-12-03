import Foundation

/// Where session recordings go.
public enum RecordingsLocation {
    public static let pathsEnvFile = "/etc/system-config/paths.env"
    public static let artifactsSubfolder = "Agent Screen Recordings"

    public struct Resolved: Equatable, Sendable {
        public let directory: URL
        /// Which setting chose it, for `status` and the README's promise.
        public let source: String
    }

    /// The first that is set: AGENTIC_SCREENS_RECORDINGS_DIR;
    /// SC_AGENT_RECORDINGS_DIR; "$SC_ARTIFACTS_DIR/Agent Screen Recordings"
    /// (SC_ARTIFACTS_DIR from the environment, else from paths.env); else
    /// ~/Movies/Agentic Screens. Empty values count as unset.
    public static func resolve(env: [String: String], pathsEnvContents: String?, home: String) -> Resolved {
        func value(_ key: String) -> String? {
            guard let v = env[key]?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
            return v
        }
        func url(_ path: String) -> URL {
            let expanded = path == "~" ? home : (path.hasPrefix("~/") ? home + path.dropFirst(1) : path)
            return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        }
        for key in ["AGENTIC_SCREENS_RECORDINGS_DIR", "SC_AGENT_RECORDINGS_DIR"] {
            if let v = value(key) { return Resolved(directory: url(v), source: key) }
        }
        if let v = value("SC_ARTIFACTS_DIR") {
            return Resolved(directory: url(v).appendingPathComponent(artifactsSubfolder, isDirectory: true), source: "SC_ARTIFACTS_DIR")
        }
        if let text = pathsEnvContents, let v = parseEnvFile(text)["SC_ARTIFACTS_DIR"], !v.isEmpty {
            return Resolved(directory: url(v).appendingPathComponent(artifactsSubfolder, isDirectory: true),
                            source: "\(pathsEnvFile) SC_ARTIFACTS_DIR")
        }
        return Resolved(directory: url(home + "/Movies/Agentic Screens"), source: "default")
    }

    /// KEY=VALUE lines; `#` comments, blank lines and lines without a valid
    /// key are skipped; an `export ` prefix and one pair of matching quotes
    /// around the value are removed.
    public static func parseEnvFile(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq])
            guard isKey(key) else { continue }
            var value = String(line[line.index(after: eq)...])
            if value.count >= 2, let f = value.first, f == "'" || f == "\"", value.last == f {
                value = String(value.dropFirst().dropLast())
            }
            out[key] = value
        }
        return out
    }

    private static func isKey(_ s: String) -> Bool {
        guard let f = s.unicodeScalars.first, f == "_" || CharacterSet.letters.contains(f) else { return false }
        return s.unicodeScalars.allSatisfy { $0.isASCII && ($0 == "_" || CharacterSet.alphanumerics.contains($0)) }
    }
}

/// Recording file names: `YYYY-MM-DD_HHMM_<session>_<host>.mp4`.
public enum RecordingName {
    public static func baseName(start: Date, session: String, url: String, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd_HHmm"
        return "\(f.string(from: start))_\(session)_\(sanitizedHost(url))"
    }

    /// The URL's host, lower-cased, with anything but letters, digits, `.`
    /// and `-` turned into `-`; `local-file` for file URLs, `about` for
    /// about: pages, `unknown` otherwise.
    public static func sanitizedHost(_ url: String) -> String {
        guard let u = URL(string: url), let scheme = u.scheme?.lowercased() else { return "unknown" }
        if scheme == "file" { return "local-file" }
        if scheme == "about" { return "about" }
        guard var host = u.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return "unknown" }
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        let mapped = String(host.unicodeScalars.map { c -> Character in
            (c.isASCII && (CharacterSet.alphanumerics.contains(c) || c == "." || c == "-")) ? Character(c) : "-"
        })
        let trimmed = String(mapped.prefix(63))
        return trimmed.isEmpty ? "unknown" : trimmed
    }

    /// A URL fit for a synced timeline: scheme, host, port and path; no
    /// credentials, query or fragment (they carry tokens).
    public static func redactedURL(_ url: String) -> String {
        guard var c = URLComponents(string: url), c.scheme != nil else {
            let cut = url.firstIndex { $0 == "?" || $0 == "#" } ?? url.endIndex
            return String(url[..<cut]).trimmingCharacters(in: .whitespaces)
        }
        c.user = nil
        c.password = nil
        c.query = nil
        c.fragment = nil
        return c.string ?? url
    }

    /// `dir/base.ext`, or `dir/base-2.ext`, `-3`... when taken: a recording
    /// never replaces another.
    public static func uniqueURL(in dir: URL, base: String, ext: String, exists: (URL) -> Bool) -> URL {
        var candidate = dir.appendingPathComponent("\(base).\(ext)")
        var n = 2
        while exists(candidate) {
            candidate = dir.appendingPathComponent("\(base)-\(n).\(ext)")
            n += 1
        }
        return candidate
    }
}
