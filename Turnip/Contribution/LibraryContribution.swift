import Foundation

/// Turns saved `LibraryClip`s into `SourceContribution` jobs using the poses stored in
/// `SourcePoseStore`, for clips named or edited in Profile after saving and for Settings'
/// saved-clip backfill (`docs/CONTRIBUTION_DESIGN.md` §3.3, §5.2).
///
/// Mirrors `ContributionPlan`'s privacy and quality rules:
/// - Only clips marked as the user (`isMe`) with at least one trick name and a stored pose.
/// - One pose sequence per `sourceAssetID` (preferring an already-contributed pose track when one
///   exists, otherwise the first `isMe` clip's pose track), so a multi-person video never
///   overwrites one person's farm pose with another's.
/// - Rejects any source whose clips exceed `ContributionPlan.unusableGapFraction` (>60% gaps).
enum LibraryContribution {
    static func normalizedNameSet(_ names: [ClipName]) -> Set<String> {
        Set(names.map { TrickVocabulary.farmNormalized($0.name) })
    }

    static func knownNames(of clip: LibraryClip, in vocabulary: TrickVocabulary) -> [ClipName] {
        clip.names.filter { vocabulary.knows($0.name) }
    }

    /// Whether `clip` has at least one vocabulary name that differs from what the farm already
    /// holds for it (`contributedNames`).
    static func needsVocabularyContribution(_ clip: LibraryClip, vocabulary: TrickVocabulary) -> Bool {
        guard clip.isMe, clip.poseID != nil, !clip.names.isEmpty else { return false }
        let known = knownNames(of: clip, in: vocabulary)
        guard !known.isEmpty else { return false }
        return normalizedNameSet(known) != normalizedNameSet(clip.contributedNames ?? [])
    }

    /// Which pose track owns `sourceAssetID` on the farm: prefers a track that already has a
    /// contributed clip so later clips from another person in the same video never replace its
    /// pose blob, otherwise falls back to the first `isMe` clip with a stored pose.
    static func primaryPoseID(for sourceAssetID: String, in clips: [LibraryClip]) -> String? {
        let mine = clips.filter { $0.sourceAssetID == sourceAssetID && $0.isMe && $0.poseID != nil }
        return mine.first(where: { $0.contributedNames != nil })?.poseID ?? mine.first?.poseID
    }

    /// Saved clips ready for backfill: marked as the user, carrying a stored pose on their video's
    /// primary track, holding at least one vocabulary name not yet confirmed on the farm, and not
    /// already queued in the outbox. Pure and synchronous (no disk I/O), safe for Settings to read
    /// directly.
    static func eligibleBackfillClips(
        in clips: [LibraryClip], vocabulary: TrickVocabulary, excluding queuedIDs: Set<UUID> = []
    ) -> [LibraryClip] {
        var primaryBySource: [String: String] = [:]
        return clips.filter { clip in
            guard !queuedIDs.contains(clip.id), needsVocabularyContribution(clip, vocabulary: vocabulary) else {
                return false
            }
            let primary: String?
            if let cached = primaryBySource[clip.sourceAssetID] {
                primary = cached
            } else if let resolved = primaryPoseID(for: clip.sourceAssetID, in: clips) {
                primaryBySource[clip.sourceAssetID] = resolved
                primary = resolved
            } else {
                primary = nil
            }
            return clip.poseID == primary
        }
    }

    /// Builds `SourceContribution` payloads for `targetClips`, reading each source's pose through
    /// `pose(poseID)` and enforcing `ContributionPlan.unusableGapFraction`.
    ///
    /// - When `requireKnownVocabularyName` is `true` (saved-clip backfill), only clips with an
    ///   unsent vocabulary name are included so backfill doesn't repeatedly re-suggest unknown
    ///   candidates.
    /// - When `requireKnownVocabularyName` is `false` (explicit edit/naming in Profile), any clip
    ///   whose names differ from `contributedNames` is included so `ContributionOutbox` both
    ///   uploads known names and suggests new ones to `/api/labels/candidates`.
    static func sources(
        for targetClips: [LibraryClip],
        in allClips: [LibraryClip],
        pose: (String) -> ContributionPose?,
        vocabulary: TrickVocabulary,
        requireKnownVocabularyName: Bool
    ) -> [SourceContribution] {
        var sourceOrder: [String] = []
        var clipsBySource: [String: [LibraryClip]] = [:]
        for clip in targetClips {
            if clipsBySource[clip.sourceAssetID] == nil {
                sourceOrder.append(clip.sourceAssetID)
            }
            clipsBySource[clip.sourceAssetID, default: []].append(clip)
        }

        var result: [SourceContribution] = []
        for sourceAssetID in sourceOrder {
            guard let primaryPoseID = primaryPoseID(for: sourceAssetID, in: allClips) else { continue }
            let candidates = (clipsBySource[sourceAssetID] ?? []).filter { clip in
                guard clip.isMe, !clip.names.isEmpty, clip.poseID == primaryPoseID else { return false }
                if requireKnownVocabularyName {
                    return needsVocabularyContribution(clip, vocabulary: vocabulary)
                }
                return normalizedNameSet(clip.names) != normalizedNameSet(clip.contributedNames ?? [])
            }
            guard !candidates.isEmpty, let storedPose = pose(primaryPoseID) else { continue }
            let usable = candidates.filter { clip in
                let window = TrickWindow(startTime: clip.startTime, endTime: clip.endTime)
                return storedPose.gapFraction(in: [window]) <= ContributionPlan.unusableGapFraction
            }
            guard !usable.isEmpty else { continue }
            result.append(SourceContribution(
                videoID: VideoIdentity.videoID(forAssetIdentifier: sourceAssetID),
                pose: storedPose,
                clips: usable.map { clip in
                    ClipContribution(
                        clipID: clip.id,
                        window: TrickWindow(startTime: clip.startTime, endTime: clip.endTime),
                        autoDetected: clip.isAutoDetected,
                        names: clip.names,
                        proposal: clip.proposal)
                }))
        }
        return result
    }
}
