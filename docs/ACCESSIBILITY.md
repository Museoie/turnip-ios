# Turnip — Accessibility checklist (v1 screens)

*From issue [#22](https://github.com/hoiekim/turnip-ios/issues/22).*

None of the v1 screen issues mention accessibility, and `UIUX.md` scopes itself to
"screens and transitions, not pixels" — so this is the checklist each v1 screen is built
against. Every screen named below has now been built and swept against it; a new screen, or
a new control on an existing one, is checked against the cross-cutting rules at the bottom on
its own pull request rather than retrofitted later.

Two conventions this codebase settled on while applying it, worth knowing before adding a
control:

- **A spoken string is built in a named type, not inline in the view.** `VideoTileView`,
  `ClipListAccessibility` and `ProcessingAnnouncements` each hold the wording for their
  screen, which is what makes it assertable — a label that drops a clause crashes nothing and
  only mis-speaks.
- **A touch target is widened with `contentShape`, not with `frame`.** A frame re-centers the
  drawn glyph inside the larger box and moves it; `contentShape([.interaction, .accessibility],
  Rectangle().inset(by: -N))` grows the region a finger and VoiceOver's focus ring get while
  leaving layout alone. Both kinds are named explicitly, since the interaction shape alone
  does not move the focus ring.

## Per-screen items

### Settings (UIUX §1a, #163) — done

- Reachable from the gear button on both Home and Profile (`accessibilityLabel` "Settings",
  identifier `settings-button`), which VoiceOver reads the same as any other icon button — no
  separate affordance needed since it isn't decorative.
- Every control carries a stable `accessibilityIdentifier`: `settings-analysis-mode` (the
  segmented picker), `settings-auto-add-album`, `settings-album-name` (only present while the
  toggle above is on), `settings-granularity`, `settings-contribute-clips` (only in a build
  that points at a farm), `settings-contribution-waiting` (only while clips wait to upload),
  `settings-done`.
- The granularity `Stepper` exposes the `.adjustable` trait natively (SwiftUI's `Stepper`
  already does — no extra work), so VoiceOver can change it with increment/decrement gestures
  without a drag.
- Section footers explain each option in plain language rather than relying on the control's
  own label alone — read on entry to the section, same as any other `Form` footer.

### Camera (UIUX §1b) — done

- The record button carries the state: "Start recording" / "Stop recording" as its label, so
  the red shape's change is never the only signal. It is disabled, and dimmed, for the brief
  wait after Stop while the take's live results finish scoring.
- The live pose skeleton drawn over the preview is decorative feedback about what the model
  sees, not information a VoiceOver user needs to act on: it is hidden from the accessibility
  tree (`isAccessibilityElement = false` on the preview view) rather than announced ten times
  a second. Confident joints only, green on the live picture; there is no text over it.
- Manual controls are labeled buttons. The ones that would interrupt the take — lens pills,
  flip, format menu — are disabled, and dimmed, while recording rather than hidden, so their
  state is announced. **Flash and exposure stay live while recording on purpose:** both are
  capture adjustments whose whole use is mid-take (the torch is the light the take is shot
  under), and the system camera keeps them available for the same reason.
- The active lens pill carries `.isSelected`. The yellow fill is otherwise the only thing
  that marks it, which a listener never sees.
- Reached by the gallery's camera tile: one element and a button, "Camera", hinted "Records a
  new video." (`gallery-camera-tile`). While the camera is up, the pager and tab bar under it are
  hidden from VoiceOver, so focus can't wander behind the preview.
- Identifiers: `camera-cancel`, `camera-record`, `camera-lens-<label>`, `camera-flip`,
  `camera-flash`, `camera-exposure-toggle`, `camera-exposure-slider`, `camera-format-menu`,
  `camera-open-settings`.

### Home / Video Gallery (#16) — done

- Each video tile is one accessible element: `accessibilityLabel` "Video, 12 seconds,
  Sep 4, 2026 at 3:04 PM" (spoken duration via `VideoDurationFormatter.accessibilityString`,
  not the `m:ss` badge text — "0:12" is announced "zero twelve"), `.isButton` trait, and the
  grid announces its count ("1 video" / "N videos") on entry.
- Duration badge: white text on a black-60% capsule scrim (4.5:1 against any frame), not a
  shadow that assumes dark footage.
- The grid's first tile opens the camera (`gallery-camera-tile`, see Camera above). It isn't a
  video, so the count the grid announces leaves it out.
- On iPhone Duo the tab bar's icons, Home's filter, and the settings control (on both root tabs)
  move into the vertical bar's column, keeping their labels, values, traits and identifiers. Every screen past
  the root moves its top controls there the same way, keeping theirs too; a control that shows
  as a glyph there instead of its word keeps the word as its label ("Clip it", "Select",
  "Cancel"). Held upright, the inner display draws Home's filter and the settings control beside
  the status UI's corner block instead of in the pages' bars, and the Profile's pushed screens
  put their bars' trailing items in a row under the bar, all with the same labels, values,
  traits and identifiers.
- Stable `accessibilityIdentifier`s: `video-grid`, `video-tile-<localIdentifier>`,
  `limited-access-banner`, `select-more-videos`, `resolution-banner`,
  `cancel-video-resolution`, `photos-access-denied`, `open-settings`, `settings-button`,
  `gallery-filter-button` (`accessibilityLabel` "Filter", `accessibilityValue` the active
  filter's name — the filled-vs-outline glyph that marks an active filter is otherwise purely
  visual; its `Menu` rows carry no identifiers of their own, since XCUITest reaches a system
  menu's items by label/text, not identifier, the same as `CameraCaptureView`'s existing format
  menu — disabled, not hidden, without library access, so VoiceOver announces it as unavailable
  rather than omitting it), `clear-gallery-filter`.

### Processing (#17) — done

- Progress and failure are announced. The API is `UIAccessibility.post(notification:
  .announcement, argument:)`, not SwiftUI's `AccessibilityNotification.Announcement`, which is
  iOS 17+ against a 16.0 floor (`IPHONEOS_DEPLOYMENT_TARGET` in `project.yml`).
- **A run speaks four times, not once per frame.** The pipeline reports every processed frame
  and VoiceOver queues announcements rather than coalescing them, so posting each one buries
  the screen's own controls under minutes of speech. `ProcessingAnnouncements` speaks a report
  only when the run crosses into a new quarter of its length — "Analyzing frame 400 of 1200".
  A run whose track reports no frame rate has no quarters, so it speaks its first report and
  then stays quiet; a bare counter repeated every frame carries nothing to act on.
- The failed state is announced with the reason the screen shows. It replaces the page content
  in place rather than pushing, so there is no screen-change notification either — the
  announcement is the only signal a listener gets.
- The empty result is announced on Clip List instead, where its "No tricks found" empty state
  lives: a run that detects nothing still navigates, and an announcement posted into a
  simultaneous screen change is the one VoiceOver drops. A run that *did* find clips is read
  off Clip List's grid label ("3 clips") for the same reason — see that section below.
- The progress bar carries the frame counter as its `accessibilityValue`, so the count is
  reachable from the bar itself and not only from the `Text` beside it.
- Cancel is reachable and labeled throughout the run.
- "Clip it" is a text button, so its label is its title. It is on screen only while idle.
- Identifiers: `processing-cancel`, `processing-back`, `processing-clip-it`, `analysis-progress`,
  `processing-retry`, `processing-back-home`, `cancel-browsing`.

### Clip List (#11) — the first grid, retired

Clip List became part of Name Clips on 2026-10-27 (UIUX §3, §3a). The items below are that
grid's history. A new grid came back in front of Name Clips on 2026-11-16; what it does is
under "Clip List (UIUX §3)" below.

- **The grid states its count on entry** ("3 clips" / "1 clip" / "No clips"), the same way
  Home's does. This is how a run's *result* reaches a listener: a run that found clips announces
  nothing of its own, because an announcement posted into the simultaneous screen change is the
  one VoiceOver drops, which leaves the grid's own label to carry the outcome. The `ScrollView`
  has to be declared an accessibility container for the label to be read at all.
- **Each clip card is one accessible element**, labeled with its position, its spoken length
  and its trash decision: "Clip 2 of 3, 2.4 seconds, kept". One element rather than four — a
  tile, a trash button, a timeline and a caption, none of which names the clip, is not a usable
  way to hear a grid. The caption is hidden from the tree, since the card's label carries it.
  - The original video is labeled "Original video, 1 minute, 3 seconds, kept" and is not
    counted among the clips: it stands for the source already in Photos, not a detection.
  - The two trash decisions are described differently because they *are* different. The
    original's is a reversible instruction to Save Clips ("will be deleted"); a derived clip's
    removes the card outright ("discarded").
  - A card whose frame has not decoded appends "thumbnail placeholder". Opacity is otherwise
    the only signal that the tile is showing a grey square.
- **The keep/discard toggle is reachable as an action on the card**, named for what the tap
  does ("Discard clip" / "Delete original after saving" / "Restore"). The visible 28 pt button
  stays in the tree as its own element too — it is additive, not a replacement, and the
  screenshot UI tests reach it by label.
- "Save Clips" carries what it commits to as its `accessibilityValue`: "Saves 3 clips to Photos",
  plus "and deletes the original video" when that toggle is set. Deleting the source is the one
  irreversible thing the button does and is never left to a dimmed thumbnail to convey. Its
  disabled state (during a save) is announced natively by `.disabled`.
- **The save announces its start and its completion.** The overlay that replaces the grid is a
  spinner with no accessible text, and the screen then pops to Home, so without these the only
  completion signal is the spinner leaving — which is exactly the item the retired export
  confirmation screen (#19) handed over. A run with no clip to write speaks neither. A failed
  run never speaks completion; its alert is a `UIAlertController`, which VoiceOver announces on
  presentation. The completion is posted just before the pop to Home, so it goes out a second
  later (`postAccessibilityAnnouncementAfterScreenChange`): VoiceOver drops an announcement
  posted while the screen is changing.
- Per-clip failures name their clip ("Clip 2 of 3: Export failed — …") by the card's own
  position, so the number leads back to the card that failed. A grid of one clip has nothing to
  disambiguate, so it stays unnumbered.
- After a partial failure, a clip that already landed carries a "Saved to Photos" marker, read
  as its own element after the card. A retry writes only the unmarked clips, so Save Clips'
  value and the start and completion announcements count those, not every card on screen.
- The zero-tricks notice is announced once the push onto the Clip List has settled, through
  the same delayed post, and **does not dismiss itself while a screen
  reader is running** — a notice on a five-second timer can expire before VoiceOver reaches it.
  It waits for a tap instead (`GlassNoticeView.isScreenReaderRunning`).
- No auto-playing loops when `accessibilityReduceMotion` is on; respect
  `UIAccessibility.isVideoAutoplayEnabled` (iOS 13.0+, no availability gate needed on the
  iOS 16 floor). Both switches are read through the shared `mayAutoplayVideoLoops`, which the
  clip editor's preview uses too — a per-screen copy is how one of them ends up ungated.
- Identifiers: `clip-grid`, `clip-list-back`, `clip-card-<n>` / `clip-card-original`,
  `clip-trash-toggle`, `add-clip`, `save-clips`, `no-tricks-notice`. The toggle's identifier
  is one value across both states — the state belongs in the label, which is where the
  screenshot tests read it from.

### Clip Detail / Editor (#18) — done in code; **the on-device VoiceOver pass is still owed**

- Trim handles expose the adjustable behavior with 0.1 s steps so start and end can be set
  without dragging — a pure-gesture trim UI with no VoiceOver alternative is unusable
  non-visually. Note that SwiftUI has no `.isAdjustable` trait to add: `accessibilityAdjustableAction`
  is the whole mechanism, and it is what makes VoiceOver announce "adjustable" and route
  swipe-up/down. Each handle's value is spoken ("2.4 seconds"), not read off the "2.4s" badge.
- **The crop area has the same non-visual path.** Framing a clip is pinch, two-finger rotate
  and drag, none of which a VoiceOver user can perform, which would leave the editor's whole
  purpose unreachable. Named actions — zoom in/out, rotate either way, move in four
  directions — set the keyframe at the playhead through the same view-model calls the
  gestures commit (UIUX §4, Rev 19), so the two paths cannot diverge. Steps live in
  `CropAdjustmentStep`. The crop area's value spells out the zoom and turn at the playhead
  ("Zoom 125%, turned 3° clockwise"), in the units the actions step by
  (`CropAdjustmentDescription`), so a zoom or a turn is heard to have done something. It also
  offers Reset follow, Previous keyframe, Next keyframe, Add keyframe, Remove keyframe and
  Apply zoom and turn to all keyframes.
- **The follow crop** (UIUX §4, Rev 16, Rev 23): "Edit clip" stays the screen's header,
  drawn clear in the top row. The follow lane is one adjustable element labeled "Follow keyframes": its value counts the
  keyframes and says where the playhead is, and a swipe up or down scrubs a tenth of a
  second, the trim handles' step — without it the lane is a pure drag surface. The lane's
  trailing button reads "Add keyframe" or "Remove keyframe" for what a tap does at the
  playhead, and the crop area's Apply zoom and turn to all keyframes takes the zoom and turn
  at the playhead, so both choices of the long press on a diamond, a gesture VoiceOver can't
  aim, have a reachable twin. Hollow and filled diamonds differ in fill, not only color. "Nothing to follow" uses
  the same notice as "No horizon found".
- **The framing toggles** (UIUX §4, Rev 35) show on and off by color alone, so the state is
  spoken as a value: each is labeled for what it is ("Auto follow", "Auto rotate") with the
  value "On" or "Off", and the identifier is one value across both states, where the UI tests
  read the value. The tip a tap shows for about 1.5 s is hidden from VoiceOver, which would
  never reach it in time, and its words are posted as an announcement instead, Auto rotate's
  once its detection lands. A clip without pose analysis keeps "Reset follow" as a plain
  button.
- Player controls labeled. The scrub track carries a label, its position as a value, and an
  adjustable action seeking ±1 s: without one it is a pure drag surface, where a listener can
  hear where playback stands but has no way to move it.
- Keep/discard is not the editor's decision — the list's own toggle owns it. The editor's
  Delete is its own labeled, reachable element.
- Touch targets: trim handles, play/pause, mute and the scrub track all reach 44 pt. The follow
  lane, its keyframe button and the trim timeline are drawn thinner than that, and their touch
  regions reach past what is drawn above and below to keep it (`touchTarget`). The gap between
  the lane and the timeline is the sum of the two reaches facing each other
  (`ClipEditorView.laneToTimelineSpacing`): a smaller one lets the later-drawn timeline take the
  overlap and leaves the lane short of 44 pt.
- No auto-playing preview loop when reduce motion is on: the preview parks on the window's
  first frame and Play starts it on request.
- Identifiers: `clip-editor-back`, `clip-editor-crop-surface`,
  `auto-rotate-button`, `trim-start-handle`, `trim-end-handle`, `playback-play-pause`,
  `playback-mute`, `playback-position`, `auto-follow-button`, `reset-follow-button`,
  `follow-lane`, `follow-keyframe-button`, `nothing-to-follow-notice`.
- **Still owed:** a real VoiceOver pass on device, plus Accessibility Inspector's audit.
  Everything above is verified by CI and by unit tests over the spoken strings and the gates,
  which is not the same as having listened to the screen — a focus order that reads badly, or
  a step size that turns out too coarse to frame with, only shows up on hardware. This line
  stays until someone has run it there.

### Export Confirmation (#19) — retired

- The screen is gone (UIUX decision 6): the save happens inline, now on Clip List and Name Clips.
  Its one item moved there — see the save announcements under Name Clips.

### Clip List (UIUX §3)

Built:

- **The grid states its count on entry** ("3 clips" / "1 clip"), declared an accessibility
  container so the label is read at all. This is how a run's result reaches a listener, as it
  was on the first grid. A run that found nothing lands on an empty state whose "No tricks
  found" is announced once the push has settled.
- **Each tile is one element**, Name Clips' card in its tile form: "Clip 2 of 3, 2.4 seconds",
  then ", saved to Photos" after a partial failure, and ", named cork and gainer" once it has
  names. The caption under the tile, which shows the length and the names, is hidden from the
  tree, since the label carries both. `.isButton`, hinted "Opens the clip to name it"; its value
  is the timeline's words, and a tile whose frame hasn't decoded appends "thumbnail placeholder".
- The header's controls are labeled "Back to Home", "Add clip" and "Select" ("Cancel" while
  selecting). "Save Clips" carries what it commits to as its value ("Saves 3 clips to Photos"),
  and its save speaks Name Clips' announcements: starting, finished, and each failure numbered
  by the clip it belongs to. With no clip, the bar offers "Analyze clips" with "Clip manually"
  under it ("Clip manually" alone on a camera take with no Processing screen under it).
- **Selecting** is read off the title ("2 Selected") and each tile: a marked tile carries the
  selected trait, and every tile's hint becomes "Marks the clip for deleting". The bar's button
  says how many clips it deletes ("Delete 2 Clips") and deletes them with no confirmation in
  between. The check circle drawn on a tile is hidden from the tree; the trait carries it.
- Each tile's caption shows its names as chips on one line, the last cut short when they run out
  of room; they are hidden from the tree with the rest of the caption, since the tile's label
  reads every name in full.
- The tiles loop under the same gate as Name Clips' card: none under Reduce Motion or with video
  autoplay off, where each tile shows its poster.
- Identifiers: `clip-grid`, `clip-list-back`, `add-clip`, `clip-list-select`, `clip-tile-<n>`,
  `clip-list-save`, `clip-list-delete`, `start-analysis` (the empty state's bar),
  `clip-list-clip-manually`, `no-tricks-notice`.

### Name Clips (UIUX §3a, `PROFILE_DESIGN.md` §4)

Built:

- The screen's title is the count ("2 of 4"), read on the screen change, so a listener who
  opened it from a Clip List tile hears which clip it opened on.
- Each clip's card is one element: "Clip 2 of 4, 1.5 seconds", with ", saved to Photos"
  after a partial failure, `.isButton` with the hint "Opens the clip in the editor". Its value
  is the timeline's words ("Clip from 3.0s to 4.5s of 6.0s"), the bar drawn over the card
  having no other way to be heard. "Previous clip" and "Next clip" are custom actions on the
  card, offered where there is a clip that way. The card's element is the picture alone, so
  its frame is the card's.
- The header's controls are labeled: "Back to all clips", "Add clip", and "More", whose menu holds
  "Remove this clip". Save Clips' value counts what it commits to ("Saves 2 clips to Photos").
- The save keeps Clip List's announcements: starting, finished, and each failure numbered by
  the clip it belongs to.
- The bottom bar pages with "Previous" and "Next", the last clip's "Next" being "Save Clips";
  the card's Previous clip / Next clip actions stay too, so a listener on the card moves on
  without leaving it.
- Removing the only clip left goes back to Clip List, whose empty state says so.
- Identifiers: `name-clips-back`, `name-clips-more`, `clip-card-<n>`, `name-clips-previous`,
  `name-clips-next`, `name-clips-save`.
- Each name chip is a button labeled with the name, hinted "Removes this name".
- No auto-playing loop under Reduce Motion or with video autoplay off, for the current clip and
  for the one prepared beside it alike; the card shows its poster.

Not yet, from the plan:

- The trick-name field is labeled by its placeholder, not "Trick name"; suggestions don't
  announce their position ("gainer, suggestion 1 of 3").
- The me / someone-else control reads as a segmented control with its selected segment, not
  as a value ("Who's in this clip: me").

### Profile (`PROFILE_DESIGN.md` §5–§7)

Built:

- Reached by the floating bar's profile icon ("Profile", `tab-profile`) as well as the page
  swipe, so it never depends on a gesture.
- Headed by Home's "Turnip" wordmark, one header element labeled "Turnip", the same on both
  pages; the selected tab ("Profile", selected) is what names the page.
- "Your Profile stays on this iPhone." is on the page itself, as text.
- "Needs a name" is one element and a button: "Needs a name, 3 clips". Its screen keeps Name
  Clips' rules: the title is the count ("2 of 5"), the back chevron is labeled "Back to
  Profile", and the naming controls are Name Clips' own. Unlike Name Clips, its paging has
  buttons ("Skip" / "Next", "Done" on the last clip). Its trash ("Remove clip") asks first, as
  the Clip view's "Delete Clip" does.
- Each achievement card is one element: label "Gainer, level 2", value "2 of 3 sessions to
  level 3" (a reps card: "Gainer, 10 reps", "14 of 50 reps"). The bar's fill is never the only
  signal: the same figures are printed under it. The cards don't open anything yet, so they
  carry no button trait. They scroll sideways in a carousel; "Show More", a button beside the
  section's header, reaches every one of them on the achievements page, so none depends on the
  sideways scroll.
- The achievements page's headers ("By trick", "Recently earned", "How levels and reps work")
  are headers. Each total is one element ("12, Achievements"). Each trick's tile is one element:
  label "Gainer, level 2", value the figures it prints in order ("7 of 10 sessions to level 3,
  10 reps, 14 of 50 reps, First 3 Oct 2026 · Last 12 Nov 2026"); a tile with a clip of the trick
  is a button that opens its clips.
- An achievement is announced once, as it is earned: appended to Clip List's or Name Clips'
  save announcement ("Saved 2 clips to Photos. Earned Gainer, level 1"), or spoken as the name that
  earns it is given on Needs a name or the Clip view.
- The gallery's filter and grouping are a menu button beside its heading, "Gallery options",
  whose value says whose clips show and how they group ("Me, by date and trick", "Someone else,
  not grouped"), so the filled glyph is never the only sign of the filter; a 44 pt target. It
  holds the filter's two choices, "Me" and "Someone else", the chosen one checked, and two
  toggles, "Group by date" and "Group by trick", each read with its state. Grouped by date, each day's date over its rows is a header. Each gallery
  row is one element and a button: "Gainer, 3 clips", or, holding every trick, the day it holds
  ("1 Dec 2026, 4 clips") or "All tricks, 12 clips". A row's grid announces its title the same
  way on entry ("Gainer · 1 Dec 2026, 3 clips"), and each tile is one element: its names, length and date, then "someone else"
  for a clip marked so and "video not in Photos" once its video is gone. While the grid is
  selecting ("Select"), a marked tile carries the selected trait and every tile's hint says a tap
  marks it; the title says how many are marked ("3 Selected"), and "Delete 3 clips" asks first
  ("Delete 3 clips?", then "Remove from Profile" / "Remove and Delete Videos from Photos").
- The Clip view's player never auto-plays under Reduce Motion or with video autoplay off;
  Needs a name's cards follow the same rule. Its controls are Processing's scrub bar: "Play" /
  "Pause", the scrub track ("Playback position", where playback stands as its value) and
  "Mute" / "Unmute", each a 44 pt target. The picture is one element, "Clip video", whose
  actions "Previous clip" and "Next clip" reach the clips a swipe sideways does. The swipe up
  that brings the names up has a button too: the clip's names over the scrub bar ("Cork +
  Hook", hint "Edits the clip's names"), a 44 pt target. The trash ("Delete Clip") asks first,
  naming both choices ("Remove from Profile", "Remove and Delete Video from Photos").
- While an iCloud-only clip downloads, its player says "Downloading from iCloud…" with the
  progress as its value ("42 percent"); a failed download says so in words, with "Try Again".
- Identifiers: `tab-profile`, `profile`, `settings-button`, `profile-privacy-note`, `profile-empty`,
  `needs-a-name`, `needs-a-name-screen`, `needs-a-name-primary`, `needs-a-name-back`,
  `needs-a-name-remove`, `achievement-<trick>-<kind>`, `achievements-carousel`,
  `achievements-show-more`, `achievements-screen`, `achievements-totals`,
  `achievement-tile-<trick>`, `achievements-recent`, `achievements-ladders`, `achievements-back`,
  `gallery-options`, `gallery-filter`, `gallery-group-by-date`, `gallery-group-by-trick`, `gallery-trick-<trick>`
  (grouped by trick alone), `gallery-day-<yyyy-mm-dd>` (by date alone),
  `gallery-day-<yyyy-mm-dd>-trick-<trick>` (by both), `gallery-all` (by neither),
  `gallery-day-<yyyy-mm-dd>-heading`, `trick-clips`, `trick-clips-select`,
  `trick-clips-delete`, `trick-clips-back`, `library-clip-tile`, `clip-view`, `clip-view-back`,
  `clip-view-names`, `clip-view-names-sheet`, `clip-view-date`, `clip-view-delete`,
  `playback-play-pause`, `playback-position`, `playback-mute`, `clip-play-pause`,
  `clip-downloading`, `clip-load-failed`, `clip-load-retry`. `trick-clips-back` and
  `achievements-back` exist on iPhone Duo only, where the back chevron goes down the vertical
  bar in place of the system's; the Clip view draws its own on every iPhone.

Not yet, from the plan:

- Highlights: no autoplay under Reduce Motion; a side-by-side "then and now" reads as one
  element naming both dates ("Gainer, March 2025 and September 2026"); locked highlights
  read what they are missing ("Locked: name one more gainer from before April").
- Gallery tiles will loop like Name Clips' cards, under the same autoplay rule; today they show
  a still.
- The on-device VoiceOver pass over the Profile is still owed.

## Cross-cutting rules (every v1 screen)

- **Dynamic Type**: all text uses text styles (`.body`, `.caption`, …), no fixed point
  sizes; layouts survive the largest accessibility sizes (cards wrap, don't clip). The two
  remaining `Font.system(size:)` uses are SF Symbol glyphs, not text — the "+" on the add-clip
  tile and the status-state icon.
- **Contrast**: text overlaid on video/thumbnails meets 4.5:1 against video content — use a
  scrim, don't rely on the frame.
- **Reduce Motion**: no auto-playing loops when `accessibilityReduceMotion` is on, via
  `mayAutoplayVideoLoops`.
- **Touch targets**: interactive elements ≥ 44×44 pt, widened with `contentShape` as described
  at the top rather than with `frame`.
- **Decorative glyphs stay out of the tree**: an icon whose meaning the adjacent text already
  carries is `accessibilityHidden` — otherwise a listener sits through "exclamation mark
  triangle" before reaching the sentence that matters.
- **Identifiers**: stable `accessibilityIdentifier`s on interactive elements — also what the
  screenshot UI tests hook into. Prefer an identifier over a label predicate there: a label is
  user-facing wording and will keep changing, an identifier is a contract.
- **Localization-ready**: user-facing strings built in code go through `String(localized:)`
  (SwiftUI string literals are already `LocalizedStringKey`). No translations in v1.
  - The shared design-system components (`PrimaryActionBar`, `ScrimIconButton`,
    `StatusStateView`, `GlassNoticeView`, `AccessDeniedStateView`, `RootTabView.tabButton`)
    type their title/label/message parameters as `LocalizedStringKey`, so a literal passed
    at the call site localizes (fixed in #215 — they used to take `String`, which made
    `Text(title)` resolve to the non-localizing `StringProtocol` overload). A call site
    passing a computed string localizes it where the string is built instead.
  - **Remaining gap:** `GalleryFilter.label` returns a plain `String` ("All Items",
    "Favorites"), so the filter name interpolated into Home's "No videos match …" empty
    state renders verbatim rather than localizing with the rest of the sentence.

## Not in scope

- Translations (`CFBundleDevelopmentRegion` is the only language today).
- Switch Control / Voice Control-specific work beyond what proper labels and traits give
  for free.
