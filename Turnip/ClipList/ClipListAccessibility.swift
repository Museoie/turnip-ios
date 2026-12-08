import Foundation

/// What the Clip List says out loud, and what its cards are called.
///
/// Three of this screen's states are otherwise purely visual. A card conveys its clip by
/// position in a grid and its length by a "2.4s" caption; the save puts a silent spinner
/// over a disabled grid and then pops to Home; and the zero-tricks notice fades itself out
/// after a few seconds. Each gets a spoken form here, as plain functions, so the wording is
/// assertable without a screen reader.
enum ClipListAccessibility {
    /// One card's label. `clipNumber` is `nil` for an item that isn't among the clips, whose
    /// label then goes without a position.
    ///
    /// `hasThumbnail` appends the placeholder state: a card whose frame has not decoded shows
    /// a grey square, which is information a listener otherwise has no way to reach.
    static func cardLabel(
        clipNumber: Int?,
        clipCount: Int,
        spokenDuration: String,
        hasThumbnail: Bool
    ) -> String {
        var parts: [String] = []
        if let clipNumber {
            parts.append(String(localized: "Clip \(clipNumber) of \(clipCount)"))
        }
        parts.append(spokenDuration)
        if !hasThumbnail {
            parts.append(String(localized: "thumbnail placeholder"))
        }
        return parts.joined(separator: ", ")
    }

    /// The names a Clip List tile's clip has been given, read after the card's label: the
    /// tile's caption shows them, and VoiceOver skips the caption.
    static func namesLabel(_ names: [String]) -> String {
        String(localized: "named \(ListFormatter.localizedString(byJoining: names))")
    }

    /// The selection's delete button: "Delete 3 Clips".
    static func deleteClips(count: Int) -> String {
        count == 1 ? String(localized: "Delete 1 Clip") : String(localized: "Delete \(count) Clips")
    }

    /// What Save Clips is going to do, as its `accessibilityValue`. The button says only "Save
    /// Clips", so without this the count it commits to is visible only by counting tiles.
    static func saveClipsValue(clipCount: Int) -> String {
        clipCount == 1
            ? String(localized: "Saves 1 clip to Photos")
            : String(localized: "Saves \(clipCount) clips to Photos")
    }

    /// Save Clips' value, Clip List's and Name Clips' alike: the clips it writes, then
    /// `andOriginalValue` when it saves a draft's take too.
    static func saveClipsValue(clipCount: Int, savesOriginal: Bool) -> String {
        let clipsValue = saveClipsValue(clipCount: clipCount)
        return savesOriginal ? clipsValue + " " + andOriginalValue : clipsValue
    }

    /// What a draft's Save Clips does with the take itself while the Original tile is on Keep, read
    /// after `saveClipsValue`: "and the original video".
    static var andOriginalValue: String { String(localized: "and the original video") }

    /// A failed save of a draft's take, which stops the save before any clip.
    static func originalSaveFailure(reason: String) -> String {
        String(localized: "Original video: \(reason)")
    }

    /// The Original tile's label, value and hint: what it is, what Save Clips does with the take,
    /// and what a tap changes. Once Save Clips has saved anything of the draft, the choice holds and
    /// the tile has no hint.
    static var originalLabel: String { String(localized: "Original video") }

    static func originalValue(keeps: Bool, isSaved: Bool) -> String {
        if isSaved { return String(localized: "Saved to Photos") }
        return keeps ? String(localized: "Keep, saved to Photos with the clips") : String(localized: "Discard")
    }

    static func originalHint(keeps: Bool) -> String {
        keeps ? String(localized: "Discards the original video") : String(localized: "Keeps the original video")
    }

    /// Spoken when Save Clips starts working, because the overlay that replaces the grid is a
    /// progress spinner with no accessible text of its own.
    static func saveStarting(clipCount: Int) -> String {
        clipCount == 1
            ? String(localized: "Saving 1 clip to Photos")
            : String(localized: "Saving \(clipCount) clips to Photos")
    }

    /// Spoken once every clip has landed. Without it the only completion signal is the
    /// spinner leaving, which is exactly what this screen inherited from the retired export
    /// confirmation screen's checklist item.
    static func saveFinished(clipCount: Int) -> String {
        clipCount == 1
            ? String(localized: "Saved 1 clip to Photos")
            : String(localized: "Saved \(clipCount) clips to Photos")
    }

    /// One clip's failure, numbered like its card. A run reports its failures together, so
    /// without the number a listener hearing two reasons cannot tell which clips they belong
    /// to — but a grid of one clip has nothing to disambiguate, and "Clip 1 of 1" there is
    /// pure noise.
    static func saveFailure(clipNumber: Int, clipCount: Int, reason: String) -> String {
        guard clipCount > 1 else { return reason }
        return String(localized: "Clip \(clipNumber) of \(clipCount): \(reason)")
    }

    /// "1 clip" / "N clips", read on entering the grid. A run's result is otherwise reachable
    /// only by swiping every card and counting, and a run that found nothing has to say so
    /// rather than read as an empty screen.
    static func gridLabel(clipCount: Int) -> String {
        switch clipCount {
        case 0: return String(localized: "No clips")
        case 1: return String(localized: "1 clip")
        default: return String(localized: "\(clipCount) clips")
        }
    }

    /// The zero-tricks notice's text, shared by the visible notice and its announcement so
    /// the two cannot drift.
    static var noTricksFound: String { String(localized: "No tricks found") }

    // MARK: - Filters

    /// How many clips the filters leave of how many there are: the grid's status line and its
    /// VoiceOver label, and the filter sheet's count. "23 of 97 clips shown".
    static func shownClips(shown: Int, total: Int) -> String {
        total == 1
            ? String(localized: "\(shown) of 1 clip shown")
            : String(localized: "\(shown) of \(total) clips shown")
    }

    /// The confidence filter's setting, beside its slider and as the slider's value: "Any", or the
    /// least a clip needs, "60% or more".
    static func minimumConfidence(_ value: Float) -> String {
        let percent = Int((value * 100).rounded())
        return percent == 0 ? String(localized: "Any") : String(localized: "\(percent)% or more")
    }

    /// The filter button's value, so its filled glyph isn't the only sign that a filter is on.
    static func filterState(isActive: Bool) -> String {
        isActive ? String(localized: "On") : String(localized: "Off")
    }

    /// How far reading the clips' shirt colours has got: "Reading shirt colors, 34 of 97".
    static func readingShirtColors(read: Int, total: Int) -> String {
        String(localized: "Reading shirt colors, \(read) of \(total)")
    }

    /// One clip in the filter sheet's picker: its length, and that its top couldn't be read when it
    /// couldn't, since a disabled tile otherwise says nothing about why.
    static func shirtColorClipLabel(spokenDuration: String, isUnreadable: Bool) -> String {
        guard isUnreadable else { return spokenDuration }
        return String(localized: "\(spokenDuration), no shirt color found")
    }
}
