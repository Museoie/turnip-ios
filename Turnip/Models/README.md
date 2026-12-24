# Models

The default on-device pose engine (`RTMPoseModel`, `rtmpose-t-256x192`) expects three files here:

```
rtmdet_nano_person_fp16.tflite
rtmpose_t_256x192_fp16.tflite
calibration_rtmpose_t.json
```

These files are **not committed to the repo** (see the root `.gitignore`). Release builds
(Xcode Cloud → TestFlight) download and checksum-verify them in `ci_scripts/ci_post_clone.sh`,
so they are always inside the archived app bundle. For local development, fetch them with the
commands below. The app builds and runs without them, but nothing pose-related works: the camera
records without live pose (it logs the load failure under the `LivePose` category and every take
goes through Processing), and Processing's analysis fails with a model-not-found error.

Every file in this folder is copied into the app bundle ("Why a folder reference", below). Delete
old `movenet_multipose_lightning_float16.tflite` or `movenet_thunder_int8.tflite` files if you do
not need the `TURNIP_POSE_ENGINE=movenet` fallback.

## Getting the files

The models are float16-weight, float32-I/O TFLite exports of OpenMMLab `RTMDet-nano` (person
detector, `320×320` BGR) and `RTMPose-t` (`256×192` RGB SimCC, `body7`), plus the Phase 0 LOVO
isotonic score calibration table, published on the `hoiekim/turnip-ml` **`pose-models-v1`**
GitHub Release (see `turnip-ml/PoseModels/export/README.md` for reproducible export steps).

From the repo root:

```sh
BASE_URL="https://github.com/hoiekim/turnip-ml/releases/download/pose-models-v1"
curl -fL -o Turnip/Models/rtmdet_nano_person_fp16.tflite "$BASE_URL/rtmdet_nano_person_fp16.tflite"
curl -fL -o Turnip/Models/rtmpose_t_256x192_fp16.tflite "$BASE_URL/rtmpose_t_256x192_fp16.tflite"
curl -fL -o Turnip/Models/calibration_rtmpose_t.json "$BASE_URL/calibration_rtmpose_t.json"
shasum -a 256 \
  Turnip/Models/rtmdet_nano_person_fp16.tflite \
  Turnip/Models/rtmpose_t_256x192_fp16.tflite \
  Turnip/Models/calibration_rtmpose_t.json
```

## Checking you got the right files

### Checksums and byte counts

| File | Bytes | SHA-256 | Input tensor | Output tensors |
| --- | ---: | --- | --- | --- |
| `rtmdet_nano_person_fp16.tflite` | 2,129,976 | `0677087112339a07da318313724993433fa02b82d5dcf25ee5cbb4e32fa615fa` | `[1, 320, 320, 3]` float32 | `[1, 2100, 4]` boxes, `[1, 2100, 1]` scores |
| `rtmpose_t_256x192_fp16.tflite` | 6,723,704 | `6367badd7ff3897ac5dea634896cedd0f24ef3bfbe6a360bc53b31b54cfc1a4f` | `[1, 256, 192, 3]` float32 | `[1, 17, 384]` `simcc_x`, `[1, 17, 512]` `simcc_y` |
| `calibration_rtmpose_t.json` | 10,810 | `d623e3e6c8f60fdda1895a929c77793b0c03a80e539ad64abebfaa061d0c235f` | — | Per-joint piecewise-linear calibration |

### Load-time checks

`RTMPoseModel.load()` allocates both interpreters and validates every input and output tensor
shape (rejecting mismatched files with a visible error naming both shapes). `calibration_rtmpose_t.json`
is optional at runtime; if present, it maps SimCC peak scores onto MoveNet-comparable `[0, 1]`
confidences so downstream visibility thresholds stay calibrated.

## Optional MoveNet fallback (`TURNIP_POSE_ENGINE=movenet`)

`MoveNetMultiPoseModel` remains available behind `TURNIP_POSE_ENGINE=movenet` for side-by-side
benchmarking. If you run with that environment variable, place `movenet_multipose_lightning_float16.tflite`
here as well:

```sh
curl -fL -o Turnip/Models/movenet_multipose_lightning_float16.tflite \
  "https://tfhub.dev/google/lite-model/movenet/multipose/lightning/tflite/float16/1?lite-format=tflite"
# Expected SHA-256: d4489f89e6bd6777a8b9a1a16189832131f84ff90d82fae729e670b84d7948dd (9,585,276 bytes)
```

## Why a folder reference

`project.yml` references this directory as an XcodeGen **folder reference**, not a group. That
means Xcode picks up files the moment you drop them in — you don't need to rerun `xcodegen generate`
just because the model files didn't exist yet when the project was first generated.
