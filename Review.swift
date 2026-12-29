import Foundation

struct ReviewItem: Codable, Identifiable {
    enum Kind: String, Codable {
        case decision, action
        var label: String { self == .decision ? "Decision" : "Action" }
    }

    var id: String { "\(kind.rawValue)-\(line.id)" }
    let kind: Kind
    let line: Line
    var status: Status = .suggested
    var due: Date?
    var wording: String?

    var text: String { wording ?? Self.clean(line.text) }

    // Removes hesitations and stutters for display. The transcript line stays exact.
    // "um" is a real word in German and Portuguese, so it goes only when a comma follows.
    static func clean(_ text: String) -> String {
        var result = text
        for (pattern, replacement) in [
            (#",?\s*\b(uh+|uhm|umm+|erm|um(?=,))\b(,(?=\s))?"#, ""),
            (#"\b(i|we|you|he|she|it|they|the|a|an|to|and|of|in|so|but|if|my|our|for|on|with|was|are)(\s+\1\b)+"#, "$1"),
        ] {
            result = result.replacingOccurrences(of: pattern, with: replacement, options: [.regularExpression, .caseInsensitive])
        }
        result = result.trimmingCharacters(in: .whitespaces)
        guard result != text, let first = result.first else { return text }
        return first.uppercased() + result.dropFirst()
    }

    // The microphone can pick up Mac audio, so one sentence can appear in both tracks.
    func echoes(_ other: ReviewItem) -> Bool {
        guard kind == other.kind, abs(line.time - other.line.time) < 10 else { return false }
        let mine = Self.wordSet(text), theirs = Self.wordSet(other.text)
        return Double(mine.intersection(theirs).count) >= 0.7 * Double(max(mine.count, theirs.count, 1))
    }

    private static func wordSet(_ text: String) -> Set<String> {
        Set(text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
    }

    enum Status: String, Codable { case suggested, kept, done, dismissed }

    static func suggestions(in lines: [Line]) -> [ReviewItem] {
        var results: [ReviewItem] = []
        for line in lines {
            let text = line.text.replacingOccurrences(of: "’", with: "'")
            if text.range(of: #"\b(we (agreed|decided|approved)|the decision is|we've (agreed|decided))\b"#,
                          options: [.caseInsensitive, .regularExpression]) != nil {
                results.append(ReviewItem(kind: .decision, line: line))
            }
            if text.range(of: #"\b(action item|follow up|follow-up|I'll|I will|we'll|we will|I can take)\b"#,
                          options: [.caseInsensitive, .regularExpression]) != nil {
                results.append(ReviewItem(kind: .action, line: line))
            }
        }
        return Array(results.prefix(24))
    }
}

extension Meeting {
    var reviewItems: [ReviewItem] {
        var saved = review ?? []
        let ids = Set(saved.map(\.id))
        let suggestions = briefing?.items ?? ReviewItem.suggestions(in: transcript ?? [])
        for item in suggestions where !ids.contains(item.id) && !saved.contains(where: { item.echoes($0) }) {
            saved.append(item)
        }
        return saved.sorted { $0.line.time < $1.line.time }
    }
}


// Local extractive search keeps answers linked to their original transcript.
enum TranscriptInsights {
    static let common: Set<String> = ["about", "after", "again", "also", "been", "before", "being", "could", "from", "have", "into", "just", "like", "more", "other", "some", "than", "that", "their", "there", "these", "they", "this", "those", "what", "when", "where", "which", "will", "with", "would", "your", "them", "then", "were", "said", "here", "because", "does", "much", "really", "want", "going"]
    static func words(_ text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 4 && !common.contains($0) }
    }
    static func topics(_ lines: [Line]) -> [String] {
        var counts: [String: Int] = [:]
        for line in lines { for word in Set(words(line.text)) { counts[word, default: 0] += 1 } }
        return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(12).map(\.key)
    }
    static func ranked(_ lines: [Line], terms: Set<String>) -> [Line] {
        var scored: [(line: Line, score: Int)] = []
        for line in lines {
            let score = Set(words(line.text)).intersection(terms).count
            if score > 0 { scored.append((line, score)) }
        }
        scored.sort { a, b in a.score == b.score ? a.line.time < b.line.time : a.score > b.score }
        return scored.map { $0.line }
    }
    static func matches(_ question: String, lines: [Line]) -> [Line] {
        Array(ranked(lines, terms: Set(words(question))).prefix(5))
    }
    static func summary(_ lines: [Line]) -> [Line] {
        Array(ranked(lines, terms: Set(topics(lines).prefix(6))).prefix(3)).sorted { $0.time < $1.time }
    }
}
