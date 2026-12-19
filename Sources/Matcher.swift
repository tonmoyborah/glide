import Foundation

enum SlideCommand {
    case next, previous

    var title: String {
        switch self {
        case .next: return "Next slide"
        case .previous: return "Previous slide"
        }
    }
}

/// Finds slide commands in a (possibly partial) speech transcript.
/// Phrases include the usual mis-hearings of "next slide" so the recognizer
/// doesn't need to be perfect.
enum CommandMatcher {
    static let phrases: [(String, SlideCommand)] = {
        let next = [
            "next slide", "next slides", "next side", "next sides", "next light",
            "next lied", "next sly", "next slyde", "next slade", "next lide",
            "nexslide", "nextslide", "next slider", "next flight", "next live",
            "next page", "go forward", "forward slide", "slide forward",
            "advance slide", "nest slide", "next slight", "next sled", "next slice",
            "next style", "next slot", "next lead", "next late", "nex slide",
            "next slid", "next slate", "neck slide", "necks slide",
            "next night", "next nite", "next knight", "next lights", "next line",
            "next lines",
        ]
        let previous = [
            "previous slide", "previous slides", "previous side", "previous light",
            "prior slide", "go back", "back slide", "slide back", "previous page",
            "go backward", "go backwards", "back one slide",
        ]
        return next.map { ($0, .next) } + previous.map { ($0, .previous) }
    }()

    /// Matches against a word lattice: one list of candidate spellings per
    /// spoken word (the recognizer's top word plus its alternatives).
    static func matches(segments: [[String]]) -> [Match] {
        positionedMatches(segments: segments).map(\.match)
    }

    /// Same as `matches(segments:)`, plus the index of the first word of each match.
    static func positionedMatches(segments: [[String]]) -> [(match: Match, index: Int)] {
        let words: [Set<String>] = segments.map { Set($0.map { normalize($0) }.filter { !$0.isEmpty }) }
        guard !words.isEmpty else { return [] }
        let phraseWords = phrases.map { (words: $0.0.split(separator: " ").map(String.init), joined: $0.0, command: $0.1) }

        var result: [(match: Match, index: Int)] = []
        var i = 0
        while i < words.count {
            var matched: (length: Int, match: Match)?
            for p in phraseWords {
                // Whole phrase as one candidate (e.g. "next slide" in one segment).
                if words[i].contains(p.joined), matched == nil || matched!.length < 1 {
                    matched = (1, Match(command: p.command, phrase: p.joined))
                }
                let n = p.words.count
                guard n > 1, i + n <= words.count else { continue }
                if (0..<n).allSatisfy({ words[i + $0].contains(p.words[$0]) }),
                   matched == nil || matched!.length < n {
                    matched = (n, Match(command: p.command, phrase: p.joined))
                }
            }
            if let m = matched {
                result.append((m.match, i))
                i += m.length
            } else {
                i += 1
            }
        }
        return result
    }

    /// Fed to the recognizer to bias it toward our phrases.
    static let contextualStrings = ["next slide", "previous slide", "go back", "go forward"]

    static func normalize(_ text: String) -> String {
        let lowered = text.lowercased()
        var out = ""
        out.reserveCapacity(lowered.count)
        var lastWasSpace = true
        for ch in lowered {
            if ch.isLetter || ch.isNumber {
                out.append(ch)
                lastWasSpace = false
            } else if ch == "'" {
                continue
            } else if !lastWasSpace {
                out.append(" ")
                lastWasSpace = true
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    struct Match { let command: SlideCommand; let phrase: String }

    static func commands(in text: String) -> [SlideCommand] {
        matches(in: text).map(\.command)
    }

    /// All commands in order of appearance. Overlapping matches keep the longer phrase.
    static func matches(in text: String) -> [Match] {
        let haystack = " " + normalize(text) + " "
        guard haystack.count > 2 else { return [] }

        struct Hit { let start: Int; let length: Int; let command: SlideCommand; let phrase: String }
        var hits: [Hit] = []
        for (phrase, command) in phrases {
            let needle = " " + phrase + " "
            var searchStart = haystack.startIndex
            while let r = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
                let start = haystack.distance(from: haystack.startIndex, to: r.lowerBound)
                hits.append(Hit(start: start, length: needle.count, command: command, phrase: phrase))
                // Step back one char so adjacent phrases sharing a space still match.
                searchStart = haystack.index(before: r.upperBound)
            }
        }
        hits.sort { $0.start != $1.start ? $0.start < $1.start : $0.length > $1.length }

        var result: [Match] = []
        var coveredUntil = -1
        for hit in hits where hit.start >= coveredUntil {
            result.append(Match(command: hit.command, phrase: hit.phrase))
            coveredUntil = hit.start + hit.length - 1
        }
        return result
    }

    /// Returns a failure description, or nil if every case passes.
    static func selfTest() -> [String] {
        let cases: [(String, [SlideCommand])] = [
            ("Next slide", [.next]),
            ("next slide please", [.next]),
            ("Okay, next slide.", [.next]),
            ("Next slide next slide", [.next, .next]),
            ("can we go back", [.previous]),
            ("previous slide", [.previous]),
            ("Next side", [.next]),
            ("the next slides are about revenue", [.next]),
            ("next we will talk about growth", []),
            ("going forward we expect", []),
            ("I'll go back to the previous slide", [.previous, .previous]),
            ("go back to the previous slide", [.previous, .previous]),
            ("", []),
            ("next", []),
            ("nextslide", [.next]),
            ("and then next style please", [.next]),
        ]
        var failures: [String] = []
        for (input, expected) in cases {
            let got = commands(in: input)
            if got != expected {
                failures.append("\"\(input)\" → \(got), expected \(expected)")
            }
        }
        let lattice: [[String]] = [["so"], ["we"], ["necks", "next"], ["light", "slide"], ["here"]]
        if matches(segments: lattice).map(\.command) != [.next] {
            failures.append("lattice: \(matches(segments: lattice).map(\.phrase))")
        }
        if !matches(segments: [["the"], ["next"], ["quarter"]]).isEmpty {
            failures.append("lattice false positive on 'next quarter'")
        }
        return failures
    }
}
