<h1 align="center">cat_detection</h1>

<p align="center">
<a href="https://flutter.dev"><img src="https://img.shields.io/badge/Platform-Flutter-02569B?logo=flutter" alt="Platform"></a>
<a href="https://dart.dev"><img src="https://img.shields.io/badge/language-Dart-blue" alt="Language: Dart"></a>
<br>
<a href="https://pub.dev/packages/cat_detection"><img src="https://img.shields.io/pub/v/cat_detection?label=pub.dev&labelColor=333940&logo=dart" alt="Pub Version"></a>
<a href="https://pub.dev/packages/cat_detection/score"><img src="https://img.shields.io/pub/points/cat_detection?color=2E8B57&label=pub%20points" alt="pub points"></a>
<a href="https://github.com/hugocornellier/cat_detection/blob/main/LICENSE"><img src="https://img.shields.io/badge/License-MIT-007A88.svg" alt="License"></a>
</p>

![Demo](assets/screenshots/cat_detection_demo.png)

On-device cat detection using TFLite models. Detects cats in images with breed identification, body pose estimation, face localization, and 48-point facial landmarks.

> **Non-commercial use only.** The cat face models of this package are licensed [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/), as the CatFLW dataset authors asked, and the body detection and pose models it uses from [animal_detection](https://pub.dev/packages/animal_detection) are the SuperAnimal models, licensed for academic, non-commercial use only. The Dart code is MIT, but every detection mode runs at least one of these models, so this package cannot be used in a commercial product. For commercial use of the cat face models, contact the CatFLW authors at the Tech4Animals Lab, University of Haifa. See [Model sources and licences](#model-sources-and-licences).

## Features

- Cat body detection with bounding box (SSD-based)
- Breed identification with confidence score
- Body pose estimation via SuperAnimal keypoints
- Face localization and 48-point facial landmark extraction (CatFLW)
- Truly cross-platform: compatible with Android, iOS, macOS, Windows, and Linux
- Configurable performance with XNNPACK, GPU, and CoreML acceleration

## Quick Start

Bundle the models your code uses (once, and again when that changes), from
your app's root folder:

```bash
dart run cat_detection:download_models
```

```dart
import 'package:cat_detection/cat_detection.dart';

final detector = CatDetector(mode: CatDetectionMode.full);
await detector.initialize(); // = models: CatModels.bundled()

final cats = await detector.detect(imageBytes);
for (final cat in cats) {
  print('${cat.species} at ${cat.boundingBox}');
  // breed is null when the classifier landed on a near-miss class
  if (cat.breed != null) print('Breed: ${cat.breed}');
  print('Pose keypoints: ${cat.pose?.landmarks.length}');
  print('Face landmarks: ${cat.face?.landmarks.length}');
}

await detector.dispose();
```

## Getting the models

The package ships no model files. By default your app bundles the models it
uses at build time, and `initialize()` reads them from the app's assets with no
network at runtime. Runtime downloads are opt-in. One class, `CatModels`, and
one command, `dart run cat_detection:download_models`, cover every file,
including the animal_detection files the body modes run.

| File | Size | Needed for | Weights licence |
|------|------|------------|-----------------|
| `cat_face_localizer.tflite` | 17.2 MB | face box (`full`, `faceOnly`) | CC BY-NC 4.0 (non-commercial) |
| `cat_face_landmarks_full.tflite` | 11.5 MB | 48 face landmarks (`full`, `faceOnly`) | CC BY-NC 4.0 (non-commercial) |
| `superanimal_ssdlite_float16.tflite` | 4.5 MB | body detector (`full`, `poseOnly`) | academic non-commercial (SuperAnimal) |
| `species_classifier_float16.tflite` | 6.3 MB | species and breed (`full`, `poseOnly`) | BSD-3-Clause via torchvision (ImageNet caveat) |
| `superanimal_rtmpose_s_float16.tflite` | 12.2 MB | body pose, `AnimalPoseModel.rtmpose` (the default) | academic non-commercial (SuperAnimal) |
| `superanimal_hrnet_w32_float16.tflite` | 57.3 MB | body pose, `AnimalPoseModel.hrnet` | academic non-commercial (SuperAnimal) |

`initialize()` loads only what the detector's configuration needs: the two
face models in `full` and `faceOnly` modes, plus the body detector, the
classifier and the one pose model you pick in `full` and `poseOnly` modes.
`CatDetector.modelFilesFor(mode: ..., poseModel: ...)` returns that list, and
`dart run cat_detection:download_models --list` prints the table with SHA-256
sums. See [Model sources and licences](#model-sources-and-licences) before
shipping any of them. The species mapping (`species_mapping.json`) is small
data and stays inside the package.

The cat face models come from this package's
[`models-v1` release](https://github.com/hugocornellier/cat_detection/releases/tag/models-v1),
with [Hugging Face](https://huggingface.co/hugocornellier/cat_detection-models)
as a backup host; the animal_detection files come from
[animal_detection's `models-v1` release](https://github.com/hugocornellier/animal_detection/releases/tag/models-v1)
(the classifier also from its Hugging Face mirror). Every file is checked
against its SHA-256, whichever host served it.

**A. Bundled, chosen for you (the default)**

From your app's root folder:

```bash
dart run cat_detection:download_models
```

The command scans your `lib/` for the cat_detection API you use
(`CatDetector`, `CatDetectionMode.faceOnly`, `AnimalPoseModel.hrnet`, ...),
prints what it found and why, downloads only those files and adds their
folders to your `pubspec.yaml` assets (`--no-pubspec` to skip): the cat face
models go to `assets/cat_detection/models/`, the animal_detection files to
`assets/animal_detection/models/` (see
[Using several detection packages together](#using-several-detection-packages-together)). When a choice is not a constant (for example
`mode: userChoice`), it bundles every model that choice could need. Then:

```dart
final detector = CatDetector();
await detector.initialize(); // = models: CatModels.bundled()
```

Run the command again whenever you change which models your code uses.

**B. Bundled, chosen by you**

```bash
# faceOnly mode needs only the two face models:
dart run cat_detection:download_models --models cat_face_localizer.tflite,cat_face_landmarks_full.tflite
# or every file:
dart run cat_detection:download_models --all
```

The runtime code is the same as A, and each file goes to the same folder as in
A. `--out <dir>` puts every file in that one folder instead; load them with
`CatModels.bundled(directory: '<dir>')`, which then reads every file from that
folder only. Asking for a model that was not bundled throws a
`CatModelException` with reason `notBundled`, whose message gives the exact
command and `pubspec.yaml` line that add it, with the file's own folder.

**C. Downloaded at runtime**

No build step. The files are downloaded on first use (or when you call
`download`), checked and cached in the app's support folder:

```dart
final models = CatModels.download();
final files = CatDetector.modelFilesFor(mode: CatDetectionMode.full);
if ((await models.missing(files)).isNotEmpty) {
  await models.download(files, onProgress: (p) {
    print('${p.file}: ${(p.fraction * 100).round()}%'); // reaches 1.0
  });
}
final detector = CatDetector(mode: CatDetectionMode.full);
await detector.initialize(models: models);
// models.isAvailable(file), models.remove(file), models.clearCache()
```

Each host gets 3 attempts (backoff 1 s, 2 s, 4 s) for network errors,
timeouts, HTTP 408, 429 and 5xx and wrong bytes; a 403 or 404 moves to the
next host at once. `hosts:` replaces the default hosts; spread
`CatModels.defaultHosts` to keep them as fallbacks:

```dart
CatModels.download(
  hosts: ['https://models.example.com/cat', ...CatModels.defaultHosts],
  attemptsPerHost: 3,
  timeout: const Duration(seconds: 30),
);
```

A host is a base URL; the file name is appended to it. Your own host can serve
any subset of the files: the SHA-256 check makes every host safe. A default
host stands for its kind (GitHub, Hugging Face), so the animal_detection files
still come from animal_detection's own release and mirror.

**D. Some bundled, some downloaded, the rest excluded**

Bundle the face models (the `--models` line of B), download the body models
only if the user turns on body detection, and never fetch HRNet:

```dart
final models = CatModels.bundledThenDownload(
  allowedModels: {
    'superanimal_ssdlite_float16.tflite',
    'species_classifier_float16.tflite',
    'superanimal_rtmpose_s_float16.tflite',
  },
);
final detector = CatDetector(mode: CatDetectionMode.full);
await detector.initialize(models: models);
```

Bundled files are read from the assets; files in `allowedModels` are
downloaded as in C. Anything else fails at once with reason `notAllowed`,
without touching the network.

**Your own source**

```dart
final models = CatModels.custom((file) => myStorage.read(file));
await detector.initialize(models: models);
```

The function gets a file name from the table above and returns its bytes
(your own server with authentication, an expansion file, ...).

### Using several detection packages together

cat_detection runs four files of
[animal_detection](https://pub.dev/packages/animal_detection), and
dog_detection runs the same four. They are kept once, in animal_detection's own
folder, so an app that uses cat_detection with dog_detection or
animal_detection bundles and downloads them only once:

| Files | Bundled in | Downloaded to |
|-------|------------|---------------|
| `cat_face_*.tflite` | `assets/cat_detection/models/` | the `cat_detection` cache |
| `superanimal_*.tflite`, `species_classifier_float16.tflite` | `assets/animal_detection/models/` | the `animal_detection` cache |

- `dart run cat_detection:download_models`, `dart run dog_detection:download_models`
  and `dart run animal_detection:download_models` all write the animal files
  to `assets/animal_detection/models/`. A file that is already there with the
  right SHA-256 is skipped, whichever command put it there, and the unused-file
  note never names another package's folder.
- `CatModels.bundled()` reads an animal file from
  `assets/animal_detection/models/` first, then from
  `assets/cat_detection/models/`, so an app that keeps every file in
  cat_detection's folder still works. `CatModels.bundled(directory: ...)` reads every file from that
  one folder.
- Runtime downloads (C and D) are cached per owner package: an animal file
  downloaded by `CatModels.download()` is the one `DogModels.download()` and
  `AnimalModels.download()` find, and `remove` or `clearCache` on one is seen
  by the others.

### Network notes for runtime downloads (C and D)

- **Android:** release builds need
  `<uses-permission android:name="android.permission.INTERNET"/>` in
  `android/app/src/main/AndroidManifest.xml` (debug builds have it already).
- **macOS:** a sandboxed app needs
  `<key>com.apple.security.network.client</key><true/>` in both
  `macos/Runner/DebugProfile.entitlements` and `Release.entitlements`.
- **iOS, Linux, Windows:** nothing to add.
- **Web:** the detector uses OpenCV through FFI and does not run on the web.
  The model loading API does; there, hosts must send CORS headers, which the
  web default hosts (`raw.githubusercontent.com` and Hugging Face) do.

Without network access the download fails with a `CatModelException` whose
first line sums up every attempt (for example `GitHub 3x offline; Hugging Face
3x offline`) and then says what to fix. Bundle the models (A or B) for apps
that must work offline.

### Errors

Every model loading failure is a `CatModelException` with the file, a
`reason` (`notBundled`, `notAllowed`, `offline`, `timeout`, `notFound`,
`httpError`, `checksumMismatch`, `cacheWriteFailed`), the attempts made, and
a message that says what to do:

```dart
try {
  await detector.initialize(models: CatModels.download());
} on CatModelException catch (e) {
  print('${e.file}: ${e.reason}');
}
```

## Cat Face Landmarks (48-Point)

The `landmarks` property returns a list of 48 `CatLandmark` objects representing key points on the detected cat face.

### Landmark Groups

| Group | Count | Points |
|-------|-------|--------|
| Left ear | 5 | Ear contour |
| Right ear | 5 | Ear contour |
| Left eye | 7 | Eye corners, contour, and center |
| Right eye | 7 | Eye corners, contour, and center |
| Nose bridge | 2 | Bridge left and right |
| Nose ring | 4 | Nostril outline |
| Nose tips/wings | 4 | Nose tip and wing points |
| Mouth/chin | 10 | Lips, jaw, muzzle, and chin |
| Face contour | 4 | Face outline and muzzle center |

### Accessing Landmarks

```dart
final CatFace face = cat.face!;

// Iterate through all landmarks
for (final landmark in face.landmarks) {
  print('${landmark.type.name}: (${landmark.x}, ${landmark.y})');
}
```

## Species Filtering

Only cats are returned. In `full` and `poseOnly` modes the species classifier's
label is checked before a result is emitted, and any animal identified as
something else is dropped. A `Cat` that is not a cat would break the guarantee
its own type makes, so an image containing other animals yields only the cats.

If you want every animal regardless of species, use
[animal_detection](https://pub.dev/packages/animal_detection) directly. It is
already a dependency of this package.

`minSpeciesConfidence` adds an optional second filter on classifier confidence:

```dart
final detector = CatDetector(minSpeciesConfidence: 0.35);
```

It defaults to `0.0`, meaning off, and is worth raising if you see confident
misidentifications. People are the common case, because the underlying
1000-class ImageNet classifier has no person category and must assign every crop
to some animal or object class. Note the value is not comparable with the
sibling package's: it is one class's softmax probability, and probability mass
splits across however many classes a species occupies.

`faceOnly` mode is unaffected. It runs no classifier, so there is no species to
check, and the caller has already asserted the subject.

## Breed Identification

In `full` and `poseOnly` modes, each detected cat may include a predicted breed
label and confidence score from the species classifier.

`breed` is null when no breed is known: in `faceOnly` mode, which runs no
classifier, or when the classifier's top class fell in the near-miss block
(cougar or lynx). Those are still returned as cats, since the likeliest explanation is a
domestic cat placed on a neighbouring class, but the label is withheld rather
than naming an animal the subject probably is not. Always null-check it.

```dart
final cats = await detector.detect(imageBytes);
for (final cat in cats) {
  if (cat.breed != null) {
    print('Breed: ${cat.breed}');
    print('Confidence: ${(cat.speciesConfidence! * 100).toStringAsFixed(1)}%');
  }
}
```

## Bounding Boxes

The `boundingBox` property returns a `BoundingBox` object representing the cat body bounding box in absolute pixel coordinates.

```dart
final BoundingBox boundingBox = cat.boundingBox;

// Access edges
final double left = boundingBox.left;
final double top = boundingBox.top;
final double right = boundingBox.right;
final double bottom = boundingBox.bottom;

// Calculate dimensions
final double width = boundingBox.right - boundingBox.left;
final double height = boundingBox.bottom - boundingBox.top;

print('Box: ($left, $top) to ($right, $bottom)');
print('Size: $width x $height');
```

## Model Details

| Model | File | Size | Input | Purpose |
|-------|------|------|-------|---------|
| Face localizer | `cat_face_localizer.tflite` | 17.2 MB | 224x224 | Cat face detection and bounding box |
| Landmark model (full) | `cat_face_landmarks_full.tflite` | 11.5 MB | 384x384 | 48-point facial landmark extraction |
| Body detector (animal_detection) | `superanimal_ssdlite_float16.tflite` | 4.5 MB | 320x320 | Cat body box |
| Species classifier (animal_detection) | `species_classifier_float16.tflite` | 6.3 MB | 224x224 | Species and breed |
| Body pose, RTMPose-S (animal_detection) | `superanimal_rtmpose_s_float16.tflite` | 12.2 MB | 256x256 | 24 body keypoints (default) |
| Body pose, HRNet-w32 (animal_detection) | `superanimal_hrnet_w32_float16.tflite` | 57.3 MB | 256x256 | 24 body keypoints (most accurate) |

See [Getting the models](#getting-the-models) for how the files reach your
app.

## Configuration Options

The `CatDetector` constructor accepts several configuration options:

```dart
final detector = CatDetector(
  mode: CatDetectionMode.full,               // Detection mode
  poseModel: AnimalPoseModel.rtmpose,        // Body pose model variant
  landmarkModel: CatLandmarkModel.full,      // Face landmark model variant
  cropMargin: 0.20,                          // Margin around detected body for crop
  detThreshold: 0.5,                         // SSD detection confidence threshold
  interpreterPoolSize: 1,                    // TFLite interpreter pool size
  performanceConfig: const PerformanceConfig(), // Auto acceleration
);
```

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `mode` | `CatDetectionMode` | `full` | Detection mode |
| `poseModel` | `AnimalPoseModel` | `rtmpose` | Body pose model variant |
| `landmarkModel` | `CatLandmarkModel` | `full` | Face landmark model variant |
| `cropMargin` | `double` | `0.20` | Margin around detected body crop (0.0-1.0) |
| `detThreshold` | `double` | `0.5` | SSD detection confidence threshold |
| `interpreterPoolSize` | `int` | `1` | TFLite interpreter pool size |
| `performanceConfig` | `PerformanceConfig` | `auto` | Interpreter hardware acceleration config |

## Detection Modes

| Mode | Features | Speed |
|------|----------|-------|
| **full** | Body detection + breed ID + body pose + face landmarks | Standard |
| **poseOnly** | Body detection + breed ID + body pose (no face) | Faster |
| **faceOnly** | Face localization + face landmarks on the whole image (no body, no SuperAnimal models) | Fastest |

## Background Isolate Detection

Detection always runs in a background isolate. `CatDetector` spawns and owns that
isolate during `initialize()`, so the whole pipeline (decode, SSD, species, pose,
localizer, landmarks) stays off the main thread and the UI is never blocked.
There is nothing extra to opt into:

```dart
import 'package:cat_detection/cat_detection.dart';

// initialize() loads the models and spawns the worker isolate
final detector = CatDetector(mode: CatDetectionMode.full);
await detector.initialize();

// Runs in the background isolate; the UI thread stays free
final cats = await detector.detect(imageBytes);

for (final cat in cats) {
  print('${cat.breed} at ${cat.boundingBox}');
  print('Face landmarks: ${cat.face?.landmarks.length}');
}

// Tears down the isolate and frees the native interpreters
await detector.dispose();
```

Model bytes are transferred into the isolate with `TransferableTypedData`, so the
~52 MB of weights in the default configuration move without being copied.

## Requirements

- Dart 3.10+ and Flutter 3.47.5+ (`dartcv4 2.3.1` needs `meta 1.19.0`, which
  older `flutter_test` pins rule out).
- Android `minSdk` 24 and iOS 15.0 or newer, which `flutter_litert` 4.x needs.
  Both are Flutter's defaults for new apps.
- iOS builds on Xcode 27 need an iOS 15 deployment target. Set the Runner
  target (and `platform :ios` in `ios/Podfile`) to 15.0 or newer, add the block
  below to your app's `pubspec.yaml`, then run `flutter clean`:

  ```yaml
  hooks:
    user_defines:
      dartcv4:
        ios:
          deployment_target: '15.0'
  ```

  This has to live in the app: Dart only reads hook user-defines from the root
  package, so `cat_detection` cannot set it for you.

## Performance

### Hardware Acceleration

The package automatically selects the best acceleration strategy for each platform:

| Platform | Default Delegate | Speedup | Notes |
|----------|-----------------|---------|-------|
| **macOS** | XNNPACK | 2-5x | SIMD vectorization (NEON on ARM, AVX on x86) |
| **Linux** | XNNPACK | 2-5x | SIMD vectorization |
| **iOS** | Metal GPU | 2-4x | Hardware GPU acceleration |
| **Android** | XNNPACK | 2-5x | ARM NEON SIMD acceleration |
| **Windows** | XNNPACK | 2-5x | SIMD vectorization (AVX on x86) |

No configuration needed, just call `initialize()` and you get the optimal performance for your platform.

### Advanced Performance Configuration

```dart
// Auto mode (default), optimal for each platform
await detector.initialize();

// Force XNNPACK (all native platforms)
final detector = CatDetector(
  performanceConfig: PerformanceConfig.xnnpack(numThreads: 4),
);
await detector.initialize();

// Force the GPU delegate (Metal on iOS and macOS; XNNPACK on Android since flutter_litert 4.0.0)
final detector = CatDetector(
  performanceConfig: PerformanceConfig.gpu(),
);
await detector.initialize();

// CPU-only (maximum compatibility)
final detector = CatDetector(
  performanceConfig: PerformanceConfig.disabled,
);
await detector.initialize();
```

### LiteRT Next CompiledModel

CompiledModel is on by default and covers the active body, classification,
pose, face-localizer, and face-landmark stages:

```dart
// Try GPU first, with verified CPU/stage fallback. This is the default.
await detector.initialize(useCompiledModel: true);

// Pin CompiledModel to CPU.
await detector.initialize(
  useCompiledModel: true,
  accelerators: {Accelerator.cpu},
);
```

Every requested compiled graph is compared with a plain-CPU Interpreter before
use. A numerically unsafe GPU graph retries on CompiledModel CPU; if that also
fails, only that stage uses Interpreter. Pass `useCompiledModel: false` to use
the Interpreter for every stage. `Precision.fp32` is used unless explicitly
overridden.

## Live Camera Detection

For real-time detection, pass each `camera` package image directly to the
detector. Packing happens on the caller, while color conversion, rotation,
downscaling, and inference stay in the detector worker isolate.

```dart
final cats = await detector.detectFromCameraImage(
  cameraImage,
  rotation: rotation,
  maxDim: 640,
);
```

On desktop, the frame's byte order (BGRA or RGBA) is read from
`CameraImage.format.raw`, so the same call works with camera_desktop 1.x and
2.x. Pass `isBgra` only to override it.

For lower-level integrations, use `prepareCameraFrame(...)` followed by
`detectFromCameraFrame(...)`.

## Credits

Models trained on the [CatFLW dataset](https://github.com/martvelge/CatFLW) by
Martvel et al., Tech4Animals Lab, University of Haifa.

CatFLW is licensed
[CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/). The dataset
itself is not redistributed here; obtain it from
[Kaggle](https://www.kaggle.com/datasets/georgemartvel/catflw) under its own
terms.

```bibtex
@article{martvel2023catflw,
  title={Catflw: Cat facial landmarks in the wild dataset},
  author={Martvel, George and Farhat, Nareed and Shimshoni, Ilan and Zamansky, Anna},
  journal={arXiv preprint arXiv:2305.04232},
  year={2023}
}

@article{martvel2024automated,
  title={Automated Detection of Cat Facial Landmarks},
  author={Martvel, George and Shimshoni, Ilan and Zamansky, Anna},
  journal={International Journal of Computer Vision},
  pages={1--16},
  year={2024},
  publisher={Springer}
}
```

The body detector and pose models (`full` and `poseOnly` modes) are the
SuperAnimal-Quadruped models of the Mathis Laboratory, used through
[animal_detection](https://pub.dev/packages/animal_detection). Their licence
asks you to cite:

```bibtex
@article{ye2024superanimal,
  title={SuperAnimal pretrained pose estimation models for behavioral analysis},
  author={Ye, Shaokai and Filippova, Anastasiia and Lauer, Jessy and Schneider, Steffen and Vidal, Maxime and Qiu, Tian and Mathis, Alexander and Mathis, Mackenzie Weygandt},
  journal={Nature Communications},
  volume={15},
  pages={5165},
  year={2024},
  doi={10.1038/s41467-024-48792-2}
}
```

The species classifier is a conversion of torchvision's
`MobileNet_V3_Small_Weights.IMAGENET1K_V1` (BSD-3-Clause, Copyright (c)
Soumith Chintala 2016), trained on ImageNet.

## Model sources and licences

The Dart code in this package is MIT (see [`LICENSE`](LICENSE)). The model files are separate works with their own licences, listed here file by file.

### This package's own files

| File | What it does | Original source (exact version) | Maker | Code licence | Weights licence | Training data and its terms | Commercial use | Our modifications | SHA-256 (first 16) |
|---|---|---|---|---|---|---|---|---|---|
| `cat_face_localizer.tflite` | Finds the cat face box (`full` and `faceOnly` modes) | Own model. Same bytes as `cat_face_localizer.tflite` in https://huggingface.co/hugocornellier/cat-face-landmarks (revision `8404a7a9`); training code https://github.com/hugocornellier/cat-face-landmarks-training (commit `1376de3f`, Apache-2.0) | Hugo Cornellier | Apache-2.0 (training code) | [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/); licensor Hugo Cornellier, at the CatFLW authors' request | [CatFLW](https://github.com/martvelge/CatFLW), [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/) (1768 training and 311 validation images per the model's metadata). EfficientNetB2 backbone initialised from ImageNet-pretrained Keras weights (`pretrained_backbone: true` in the metadata) | **No** (non-commercial only) | n/a (own work, published unchanged) | `a9621320ba8ca39b` |
| `cat_face_landmarks_full.tflite` | 48 face landmarks (`full` and `faceOnly` modes) | Own model. Same bytes as `cat_face_landmarks_full.tflite` in https://huggingface.co/hugocornellier/cat-face-landmarks (revision `8404a7a9`); training code as above | Hugo Cornellier | Apache-2.0 (training code) | [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/); licensor Hugo Cornellier, at the CatFLW authors' request | [CatFLW](https://github.com/martvelge/CatFLW), [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/). MobileNetV3-Large backbone initialised from ImageNet-pretrained Keras weights (`no_pretrained: false` in the metadata) | **No** (non-commercial only) | n/a (own work, published unchanged) | `1a8b09c4b30a8211` |
| `species_mapping.json` | Maps classifier outputs to cat breed labels | This package | Hugo Cornellier | MIT | n/a (data file) | n/a | Yes (MIT conditions) | n/a | `a6ea5e8b11fa40f6` |

### Files used from animal_detection

`full` and `poseOnly` modes also run these animal_detection files; `faceOnly` mode does not. `dart run cat_detection:download_models` fetches them from [animal_detection's `models-v1` release](https://github.com/hugocornellier/animal_detection/releases/tag/models-v1). Full details are in animal_detection's own "Model sources and licences" section and `NOTICE`.

| File | What it does | Original source | Weights licence | Commercial use | SHA-256 (first 16) |
|---|---|---|---|---|---|
| `superanimal_ssdlite_float16.tflite` | Body detector (`full`, `poseOnly`) | float16 TFLite conversion of the SuperAnimal-Quadruped SSDLite checkpoint, [mwmathis/DeepLabCutModelZoo-SuperAnimal-Quadruped](https://huggingface.co/mwmathis/DeepLabCutModelZoo-SuperAnimal-Quadruped) | SuperAnimal "Modified MIT": academic, non-commercial use only, non-transferable | **No** | `f2461d8b2abce44d` |
| `superanimal_rtmpose_s_float16.tflite` | Body pose, `AnimalPoseModel.rtmpose` (default) | same, RTMPose-s checkpoint | same | **No** | `e677fe25b16ab6d1` |
| `superanimal_hrnet_w32_float16.tflite` | Body pose, `AnimalPoseModel.hrnet` | same, HRNet-w32 checkpoint | same | **No** | `e8ed9197e97a5969` |
| `species_classifier_float16.tflite` | Species and breed classifier (`full`, `poseOnly`) | Conversion of torchvision `MobileNet_V3_Small_Weights.IMAGENET1K_V1` | BSD-3-Clause (torchvision); trained on ImageNet, whose terms may apply | Yes under BSD-3-Clause; check the ImageNet terms | `89be997693189429` |

Only one pose file is loaded, the one for the `AnimalPoseModel` you choose.

### What your app must do

- **Non-commercial use only.** Both the cat face models ([CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/)) and the SuperAnimal models (academic, non-commercial) forbid commercial use. Commercial permission is not this package author's to give: for the cat face models contact the CatFLW authors at the Tech4Animals Lab, University of Haifa; for the SuperAnimal models contact Prof. Mackenzie W. Mathis (mackenzie@post.harvard.edu) or the EPFL Technology Transfer Office (tto@epfl.ch).
- **Attribution ([CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/)):** keep the credit to Hugo Cornellier and the CatFLW authors, link the licence, say if you changed the models, and cite the CatFLW paper(s) in [Credits](#credits).
- **SuperAnimal:** keep its copyright and licence notice, cite Ye et al., Nature Communications 15, 5165 (2024), and do not use the models to harm any animal deliberately (a condition of that licence).
- **species classifier (BSD-3-Clause):** reproduce the torchvision copyright notice, conditions and disclaimer.
- Reproducing this package's [`NOTICE`](NOTICE) and animal_detection's `NOTICE` in your app's licences screen covers the notices. Flutter's built-in licence page collects each package's `LICENSE` file but not a file named `NOTICE`, so this package adds its `NOTICE` to that page itself (`LicenseRegistry.addLicense`, under "cat_detection models") when it first loads a model. Add animal_detection's `NOTICE` the same way if your app shows a different licences screen or uses a body mode.

### Where the files are hosted

This package ships no model files on pub.dev (only `species_mapping.json`). The two cat face models are published unchanged as assets of the [`models-v1` GitHub release](https://github.com/hugocornellier/cat_detection/releases/tag/models-v1) and mirrored on Hugging Face at [hugocornellier/cat_detection-models](https://huggingface.co/hugocornellier/cat_detection-models), pinned to commit `8a96878b9b7e00bb1aa7268f3081a63c9f8184e0`. The same bytes are also in the weights repository [cat-face-landmarks](https://huggingface.co/hugocornellier/cat-face-landmarks) with the Keras sources and training metadata, and the training code is at [cat-face-landmarks-training](https://github.com/hugocornellier/cat-face-landmarks-training). The animal_detection files come from animal_detection's `models-v1` release. Whichever host a file comes from, the downloader and `dart run cat_detection:download_models` check it against the SHA-256 in the built-in table.

### Only the models you use

An app gets only the models its code uses. `dart run cat_detection:download_models` with no flags (`--auto`) scans your app's `lib/` code and bundles only those files, including the animal_detection files when a body mode is used; `--models a,b` and `--all` choose explicitly. At runtime, `faceOnly` mode loads only the two cat face models; `full` and `poseOnly` add the body detector, the species classifier and the one pose model you chose.

## Example

The [sample code](https://pub.dev/packages/cat_detection/example) includes
matching live-camera, still-image, and video-file demos. All three paint body
pose and 48-point face landmarks; video output uses temporal smoothing and can
be replayed in the app.
