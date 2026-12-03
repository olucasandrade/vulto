import Foundation

public enum LocalServerLinks {
    public static func extract(from screen: String) -> [URL] {
        let pattern = ##"(^|[\s<>()\[\]"'`=])(?i:(https?://[^\s<>"]+))"##
        guard let candidates = try? NSRegularExpression(pattern: pattern),
              let authority = try? NSRegularExpression(pattern: #"(?i)^https?://(?:localhost|127\.0\.0\.1|\[::1\])(?::([0-9]+))?(?=[/?#]|$)"#),
              let invalidEscape = try? NSRegularExpression(pattern: "%(?![a-fA-F0-9]{2})")
        else { return [] }

        var seen = Set<String>()
        return candidates.matches(in: screen, range: NSRange(screen.startIndex..., in: screen)).compactMap { match in
            guard let prefix = Range(match.range(at: 1), in: screen),
                  let range = Range(match.range(at: 2), in: screen) else { return nil }
            let token = screen[range]
            let candidate: String
            if let delimiter = screen[prefix].last, [Character("'"), Character("`")].contains(delimiter) {
                candidate = String(token.prefix { $0 != delimiter })
            } else if screen[prefix] == "\"" || screen[prefix] == "<" {
                candidate = String(token)
            } else {
                candidate = trimProse(String(token))
            }
            let search = NSRange(candidate.startIndex..., in: candidate)
            guard let endpoint = authority.firstMatch(in: candidate, range: search),
                  let rawAuthority = Range(endpoint.range, in: candidate),
                  candidate[rawAuthority].utf8.allSatisfy({ $0 < 128 }),
                  invalidEscape.firstMatch(in: candidate, range: search) == nil,
                  !candidate.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  !candidate.contains("\\"), !candidate.contains("`"),
                  var parts = URLComponents(string: candidate),
                  let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased(),
                  ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host),
                  parts.user == nil, parts.password == nil,
                  let url = parts.url else { return nil }
            if let range = Range(endpoint.range(at: 1), in: candidate) {
                guard let port = Int(candidate[range]), (1...65535).contains(port), parts.port == port else { return nil }
            }

            parts.scheme = scheme
            parts.host = host == "::1" ? "[::1]" : host
            if (scheme == "http" && parts.port == 80) || (scheme == "https" && parts.port == 443) {
                parts.port = nil
            }
            if parts.path.isEmpty { parts.path = "/" }
            guard let key = parts.string, seen.insert(key).inserted else { return nil }
            return url
        }
    }

    private static func trimProse(_ candidate: String) -> String {
        let pairs: [Character: Character] = [")": "(", "]": "[", "}": "{"]
        let counts = Dictionary(candidate.map { ($0, 1) }, uniquingKeysWith: +)
        var extraClosers = pairs.mapValues { counts[$0, default: 0] }
        for (closer, opens) in extraClosers { extraClosers[closer] = counts[closer, default: 0] - opens }
        var text = candidate[...]
        while let last = text.last, ".,;!".contains(last) || extraClosers[last, default: 0] > 0 {
            if let count = extraClosers[last] { extraClosers[last] = count - 1 }
            text.removeLast()
        }
        return String(text)
    }
}
