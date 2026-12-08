# Turnip

**Auto-editor for tricking practice videos.** Take a raw recording of a
tricking session on your phone, and Turnip trims out the setup and wait
time, splits multi-trick recordings into one clip per trick, and
auto-crops each clip to the athlete.

Named for **turn + snip** — the two things it does.

## What it does

You film a tricking session. Turnip:

1. **Detects each trick** — finds the contiguous spans of athletic
   motion inside your recording.
2. **Trims each window** — 1 second of lead-in before the motion and 3
   seconds after it, so the landing stays in, with no walk-to-the-spot /
   wait-for-your-turn dead time.
3. **Auto-crops** — bounding box of the athlete across the trick,
   expanded to a target aspect ratio (9:16 for Reels/Shorts by default).
4. **Exports** — one clip per trick, straight to your Photos library.
   Tap-preview / tap-reject / drag-adjust each in the preview UI before
   export.

All on-device. No server, no data upload for the core auto-edit path.

## Privacy

Turnip never sends your videos anywhere. v1 has no accounts, no uploads
and no analytics. The Profile — your saved clips' trick names, levels and
reps — is computed and kept on your iPhone only. Contribution, built but not
yet released, adds an opt-in
Sign in with Apple account that sends a named clip's pose keypoints and
trick names to `turnip-farm`, only once you have agreed on its confirmation
sheet. The app asks for Photos access to show your videos, save the
clips you export and delete a saved clip's video when you ask it to, and
for camera and microphone access to record takes in the app. The App
Store privacy answers, the privacy manifest, and temp-file hygiene are
documented in
[`docs/PRIVACY.md`](docs/PRIVACY.md), which also lists what has to change
before contribution ships.

## Status

Very early, but the v1 flow now runs end to end. Home (a grid of every
video in your Photos library — the first of the v1 screens in
[`docs/UIUX.md`](docs/UIUX.md)) pushes `Processing` when you tap a video;
`Processing` runs the detection pipeline and pushes Clip List, a grid of the
detected clips; a tile opens Name Clips on that clip: one clip at a time,
where a tap opens `ClipEditor`, clips can be discarded or added, and each
gets its trick names. "Save Clips", on the grid or on the last clip, saves
the clips to Photos. The first save that could contribute offers to
switch contributing on; with it on,
a confirmation sheet asks once, then each save's named clips go to
`turnip-farm` in the background
([`docs/CONTRIBUTION_DESIGN.md`](docs/CONTRIBUTION_DESIGN.md), not yet
released).

The save also writes each clip into an on-device clip library, which the
Profile — the page before Home, a right swipe away, and the one the app
opens on once a clip is saved — is built from
([`docs/PROFILE_DESIGN.md`](docs/PROFILE_DESIGN.md), Phase 2a's core):
"Needs a name" for clips saved without names, a level (days practiced) and
rep milestones per trick, with a page of every achievement, and a gallery
grouped by trick that opens each clip to play, rename or delete it, or
selects several to delete together (`Turnip/Profile/`). Highlights, the
library's pose store and restoring the library after a reinstall are not
built yet.

Steps 4-6 of the pipeline — turning pose keypoints into trick windows and
a crop rect — are library code under `Turnip/TrickDetection/`, unit-tested
and driven by `Processing`'s pipeline rather than by a screen of their own.
How well they find tricks in real footage is measured by an evaluation test
over hand-labelled videos kept outside the repository; see
[`CONTRIBUTING.md`](CONTRIBUTING.md#detection-evaluation).

The camera runs pose inference on its live frames while a take is being
recorded, draws the skeleton on the preview, and — when live inference
covered the whole take — runs the same trick detection on those results
so the take lands on `ClipList` straight from Stop, with no second decode
(`Turnip/LivePose/`, per [`docs/LIVE_POSE.md`](docs/LIVE_POSE.md)). A take
it could not cover end to end goes through `Processing` like a tapped tile.

One directory sits outside that flow: `ModelUpdates` checks for an OTA
trick-detection model on launch and foreground, and stages it for
`TrickModel` to load. No endpoint is configured, so the check does nothing
yet.

See [`docs/DESIGN.md`](docs/DESIGN.md) for the full architecture plan
including the on-device labeling + continuous ML training that will
follow the standalone MVP, and [`CONTRIBUTING.md`](CONTRIBUTING.md) for
dev setup.

## Requirements

- iOS 16 or later (covers ~98% of active iPhones as of 2026; the
  Vision framework body-pose API technically landed in iOS 14, but
  targeting iOS 16 drops the iOS 14/15 back-compat surface with
  negligible device-coverage cost)
- No particular chip. Pose inference runs on the CPU through TensorFlow
  Lite — no Core ML or Metal delegate is configured — so every iOS 16
  device and the simulator run the same code path. Neural Engine
  delegation is a possible future option, not a requirement; see
  [`docs/DESIGN.md`](docs/DESIGN.md)
- Xcode 26.3 for building from source — the version CI verifies. Xcode 15
  is the nominal minimum but is not covered by CI; see
  [`CONTRIBUTING.md`](CONTRIBUTING.md)

## Contributing

Contributions welcome. The design doc's "Contribution ramp" section
names the areas most open to new contributors. Standard flow:

1. Fork the repo
2. Branch from `main`
3. Open a PR against `hoiekim/turnip-ios`

See [`CONTRIBUTING.md`](CONTRIBUTING.md) for dev setup, coding style, and
PR conventions.

## License

[Apache 2.0](LICENSE).

## Sibling repos (planned)

- `turnip-farm` — backend service (pose-sequence and label ingest,
  moderation, dataset export; never video)
- `turnip-ml` — Python training pipeline (trains the trick-detection
  model on contributed pose sequences and labels, and publishes it as
  an OTA model)

Both are deferred until the standalone MVP proves out on-device
accuracy; see [`docs/DESIGN.md`](docs/DESIGN.md) § "System architecture".
