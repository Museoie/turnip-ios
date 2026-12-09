import Foundation

/// A trick the Profile counts and groups by: a canonical name from the vocabulary, or the
/// normalized text of a name the vocabulary doesn't map yet, which is still the user's trick.
struct Trick: Hashable, Identifiable, Sendable {
    /// Normalized: what grouping compares.
    let key: String
    /// The vocabulary's spelling, or the normalized name for one it doesn't know.
    let name: String

    var id: String { key }

    /// The name as a title: "Gainer".
    var title: String { name.prefix(1).uppercased() + name.dropFirst() }

    /// A stable identifier fragment: the key with its spaces as dashes.
    var identifier: String { key.replacingOccurrences(of: " ", with: "-") }
}

/// Resolves names to tricks with the pipeline training uses (`docs/PROFILE_DESIGN.md` §4.4,
/// `TRAINING_DESIGN.md` §2.2): normalize, strip parentheticals, look the whole label up — as given,
/// then without parentheticals — and only on a miss split it on `-`, `/`, `+` and `,` and look up
/// each part. A part the vocabulary doesn't map keeps its normalized text, so it groups by itself
/// until a vocabulary update maps it.
enum TrickNaming {
    private static let separators: Set<Character> = ["-", "/", "+", ","]

    static func tricks(for label: String, vocabulary: TrickVocabulary) -> [Trick] {
        let normalized = TrickVocabulary.normalized(label)
        guard !normalized.isEmpty else { return [] }
        if let canonical = vocabulary.canonicalName(for: normalized) { return [trick(canonical)] }
        let stripped = TrickVocabulary.normalized(
            normalized.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: .regularExpression))
        if !stripped.isEmpty, let canonical = vocabulary.canonicalName(for: stripped) { return [trick(canonical)] }
        let parts = stripped
            .split(whereSeparator: { separators.contains($0) })
            .map { TrickVocabulary.normalized(String($0)) }
            .filter { !$0.isEmpty }
        return distinct(parts.map { part in
            vocabulary.canonicalName(for: part).map(trick) ?? Trick(key: part, name: part)
        })
    }

    /// Every distinct trick a clip's names resolve to, in the order the names give them: a combo
    /// counts once under each of its tricks.
    static func tricks(in names: [ClipName], vocabulary: TrickVocabulary) -> [Trick] {
        distinct(names.flatMap { tricks(for: $0.name, vocabulary: vocabulary) })
    }

    private static func trick(_ canonical: String) -> Trick {
        Trick(key: TrickVocabulary.normalized(canonical), name: canonical)
    }

    private static func distinct(_ tricks: [Trick]) -> [Trick] {
        var seen = Set<String>()
        return tricks.filter { seen.insert($0.key).inserted }
    }
}

/// The Profile's gallery (`docs/PROFILE_DESIGN.md` §7): saved clips with a name, grouped by trick, a
/// combo under each of its tricks, and by the day they were recorded, as the user chooses.
enum TrickGallery {
    struct Group: Identifiable, Hashable {
        let trick: Trick
        /// Newest first.
        let clips: [LibraryClip]

        var id: String { trick.key }
    }

    /// How the gallery splits its clips: under a heading per day, and into a row per trick. With
    /// neither, every clip is in one row.
    struct Grouping: Hashable {
        var byDate: Bool
        var byTrick: Bool
    }

    /// The clips one gallery row holds and the grid it opens shows: the ones the filter keeps,
    /// narrowed to one day and to one trick where the gallery groups by them.
    struct Scope: Hashable {
        let filter: Filter
        /// The day's era, year, month and day, the components a session's day is counted by
        /// (`Achievements.counts`).
        let day: DateComponents?
        let trickKey: String?
    }

    struct Row: Identifiable, Hashable {
        let scope: Scope
        /// The row's trick, when the gallery groups by trick.
        let trick: Trick?
        /// Newest first, a combo once.
        let clips: [LibraryClip]

        var id: Scope { scope }
    }

    /// A day's rows under its heading, when the gallery groups by both; otherwise the gallery's one
    /// run of rows, with no heading.
    struct Section: Identifiable, Hashable {
        let day: DateComponents?
        let rows: [Row]

        var id: DateComponents? { day }
    }

    /// Which clips the gallery shows: the user's own (the default), or the ones marked someone
    /// else. Each clip is under exactly one of the two.
    enum Filter: Hashable, CaseIterable {
        case mine
        case someoneElse

        func keeps(_ clip: LibraryClip) -> Bool {
            clip.isMe == (self == .mine)
        }
    }

    /// One group per trick with a clip the filter keeps, the trick practiced most recently first.
    static func groups(of clips: [LibraryClip], filter: Filter, vocabulary: TrickVocabulary) -> [Group] {
        groups(of: namedClips(clips, filter: filter, vocabulary: vocabulary))
    }

    /// The gallery's rows: by day, newest first, when grouped by date, and within a day (or the
    /// whole gallery) one row per trick as `groups` orders them when grouped by trick, else one
    /// row. A clip with no name is in no row. Empty when the filter keeps no named clip.
    static func sections(
        of clips: [LibraryClip], filter: Filter, grouping: Grouping, vocabulary: TrickVocabulary, calendar: Calendar
    ) -> [Section] {
        let named = namedClips(clips, filter: filter, vocabulary: vocabulary)
        guard !named.isEmpty else { return [] }
        guard grouping.byDate else {
            return [Section(day: nil, rows: rows(of: named, filter: filter, day: nil, byTrick: grouping.byTrick))]
        }
        let byDay = Dictionary(grouping: named) { day(of: $0.clip, calendar: calendar) }
        let days = byDay.keys.sorted { lhs, rhs in
            (calendar.date(from: lhs) ?? .distantPast) > (calendar.date(from: rhs) ?? .distantPast)
        }
        guard grouping.byTrick else {
            return [Section(day: nil, rows: days.flatMap { day in
                rows(of: byDay[day] ?? [], filter: filter, day: day, byTrick: false)
            })]
        }
        return days.map { day in
            Section(day: day, rows: rows(of: byDay[day] ?? [], filter: filter, day: day, byTrick: true))
        }
    }

    /// The row the gallery shows for `scope`, read the way `sections` builds it, so a grid opened
    /// from a row holds the row's clips; `nil` once it holds none.
    static func row(
        for scope: Scope, of clips: [LibraryClip], vocabulary: TrickVocabulary, calendar: Calendar
    ) -> Row? {
        let grouping = Grouping(byDate: scope.day != nil, byTrick: scope.trickKey != nil)
        return sections(of: clips, filter: scope.filter, grouping: grouping, vocabulary: vocabulary, calendar: calendar)
            .lazy
            .flatMap(\.rows)
            .first { $0.scope == scope }
    }

    static func day(of clip: LibraryClip, calendar: Calendar) -> DateComponents {
        calendar.dateComponents([.era, .year, .month, .day], from: clip.recordedAt)
    }

    /// A clip the filter keeps, with the tricks its names resolve to: at least one.
    private struct NamedClip {
        let clip: LibraryClip
        let tricks: [Trick]
    }

    private static func namedClips(_ clips: [LibraryClip], filter: Filter, vocabulary: TrickVocabulary) -> [NamedClip] {
        clips.compactMap { clip in
            guard filter.keeps(clip) else { return nil }
            let tricks = TrickNaming.tricks(in: clip.names, vocabulary: vocabulary)
            return tricks.isEmpty ? nil : NamedClip(clip: clip, tricks: tricks)
        }
    }

    private static func rows(of named: [NamedClip], filter: Filter, day: DateComponents?, byTrick: Bool) -> [Row] {
        guard byTrick else {
            let clips = named.map(\.clip).sorted(by: newestFirst)
            return [Row(scope: Scope(filter: filter, day: day, trickKey: nil), trick: nil, clips: clips)]
        }
        return groups(of: named).map { group in
            let scope = Scope(filter: filter, day: day, trickKey: group.trick.key)
            return Row(scope: scope, trick: group.trick, clips: group.clips)
        }
    }

    private static func groups(of named: [NamedClip]) -> [Group] {
        var byTrick: [String: (trick: Trick, clips: [LibraryClip])] = [:]
        for item in named {
            for trick in item.tricks {
                byTrick[trick.key, default: (trick, [])].clips.append(item.clip)
            }
        }
        return byTrick.values
            .map { Group(trick: $0.trick, clips: $0.clips.sorted(by: newestFirst)) }
            .sorted { lhs, rhs in
                let lhsLatest = lhs.clips.first?.recordedAt ?? .distantPast
                let rhsLatest = rhs.clips.first?.recordedAt ?? .distantPast
                return lhsLatest != rhsLatest ? lhsLatest > rhsLatest : lhs.trick.key < rhs.trick.key
            }
    }

    static func newestFirst(_ lhs: LibraryClip, _ rhs: LibraryClip) -> Bool {
        lhs.recordedAt != rhs.recordedAt ? lhs.recordedAt > rhs.recordedAt : lhs.id.uuidString < rhs.id.uuidString
    }
}
