/// On-device cat detection and landmark estimation using TensorFlow Lite.
///
/// This library provides a Flutter plugin for cat detection using a unified
/// multi-stage TFLite pipeline: SSD body detection, species classification,
/// body pose estimation, and face landmark extraction.
///
/// **Quick Start:**
/// ```dart
/// import 'package:cat_detection/cat_detection.dart';
///
/// // First, in the app folder: dart run cat_detection:download_models
/// // (bundles the model files your code uses; see the README).
/// final detector = CatDetector(mode: CatDetectionMode.full);
/// await detector.initialize(); // = models: CatModels.bundled()
///
/// final cats = await detector.detect(imageBytes);
/// for (final cat in cats) {
///   print('Cat at ${cat.boundingBox} score=${cat.score}');
///   if (cat.pose != null) {
///     final tail = cat.pose!.getLandmark(AnimalPoseLandmarkType.tailEnd);
///     print('Tail: (${tail?.x}, ${tail?.y})');
///   }
///   if (cat.face != null && cat.face!.hasLandmarks) {
///     final nose = cat.face!.getLandmark(CatLandmarkType.noseTipLeft);
///     print('Nose tip: (${nose?.x}, ${nose?.y})');
///   }
/// }
///
/// await detector.dispose();
/// ```
///
/// **Main Classes:**
/// - [CatDetector]: Main API for cat detection. Runs the whole pipeline in a
///   background isolate it owns, so detection never blocks the UI thread.
/// - [Cat]: Top-level detection result with body, pose and face info
/// - [CatFace]: Detected cat face with bounding box and landmarks
/// - [CatLandmark]: Single face keypoint with 2D coordinates
/// - [BoundingBox]: Axis-aligned rectangle in pixel coordinates
/// - [CatModels]: where the model files come from (bundled, downloaded at
///   run time, both, or your own loader), including the animal_detection
///   files of the body modes
/// - [CatModelException]: a model file could not be loaded, and why
///
/// **Detection Modes:**
/// - [CatDetectionMode.full]: SSD body detection + species + body pose + face landmarks
/// - [CatDetectionMode.poseOnly]: Body detection + species + body pose only
/// - [CatDetectionMode.faceOnly]: Face localizer + face landmarks, no SSD stage
///
/// **Pose Model Variants:**
/// - [AnimalPoseModel.rtmpose]: RTMPose-S (12.2MB). Fast SimCC-based decoder.
/// - [AnimalPoseModel.hrnet]: HRNet-w32 (57.3MB). Most accurate.
///
/// **Face Landmark Model Variants:**
/// - [CatLandmarkModel.full]: Single model at 384px input resolution (11.5MB)
///
/// **Licence:** the model files are for non-commercial use only (the cat face
/// models are CC BY-NC 4.0, the body models are SuperAnimal). See the README.
///
/// **Skeleton Connections:**
/// - [catLandmarkConnections]: Face landmark skeleton edges (CatFLW 48-landmark topology)
/// - [animalPoseConnections]: Body pose skeleton edges (SuperAnimal topology)
library;

export 'src/types.dart';
export 'src/cat_detector.dart' show CatDetector;
export 'src/model_loading/cat_detection_model_loading.dart';

// Re-export everything from animal_detection that consumers need
export 'package:animal_detection/animal_detection.dart'
    show
        AnimalDetector,
        Animal,
        AnimalPoseModel,
        AnimalPose,
        AnimalPoseLandmark,
        AnimalPoseLandmarkType,
        BoundingBox,
        Point,
        CropMetadata,
        animalPoseConnections,
        PerformanceMode,
        PerformanceConfig,
        Accelerator,
        Precision,
        CameraFrame,
        CameraFrameConversion,
        CameraFrameRotation,
        prepareCameraFrame,
        prepareCameraFrameFromImage,
        rotationForFrame,
        detectionSize,
        barQuarterTurns,
        FrameThrottle,
        FpsCounter,
        OneEuroFilter,
        iouLTRB,
        Mat,
        imdecode,
        IMREAD_COLOR;

export 'src/dart_registration.dart';
