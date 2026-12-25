import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:opencv_dart/opencv_dart.dart' as cv;
import 'package:animal_detection/animal_detection.dart';
import 'package:animal_detection/animal_detection_core.dart';
import '../cat_model_files.dart';
import '../types.dart';

/// In-isolate implementation of the cat detection pipeline.
///
/// Supports two modes:
/// - [CatDetectionMode.full]: SSD body detection + species classification +
///   body pose estimation + face landmarks.
/// - [CatDetectionMode.poseOnly]: Body detection + species + body pose only.
/// - [CatDetectionMode.faceOnly]: Face localizer + face landmarks, no SSD.
///
/// Uses [AnimalDetectorCore] from animal_detection for body detection,
/// species classification, and pose estimation. Cat-specific face landmark
/// extraction is handled directly.
///
/// This class runs inside the background isolate spawned by [CatDetector] and
/// is initialized from pre-loaded model bytes, since Flutter asset loading and
/// model downloads are only available on the main isolate. Consumers should use
/// [CatDetector], which owns an isolate running this core.
class CatDetectorCore {
  /// Input resolution of the bundled landmark model.
  ///
  /// Must match the bundled TFLite model's native input shape. The interpreter
  /// accepts a mismatched resize without erroring and then produces garbage
  /// coordinates, so this is declared once rather than at each call site.
  static const int _landmarkInputSize = 384;

  // Animal detection pipeline (full / poseOnly)
  AnimalDetectorCore? _animalDetector;

  // Face pipeline (full / faceOnly)
  FaceLocalizerModel? _localizer;
  LandmarkModelRunnerBase? _lm;

  /// Detection mode controlling pipeline behavior.
  final CatDetectionMode mode;

  /// Body pose model variant.
  final AnimalPoseModel poseModel;

  /// Cat face landmark model variant.
  final CatLandmarkModel landmarkModel;

  /// Margin fraction added to each side of the body bounding box before cropping.
  final double cropMargin;

  /// SSD detection score threshold.
  final double detThreshold;

  /// Number of TensorFlow Lite interpreter instances in the landmark model pool.
  final int interpreterPoolSize;

  /// Performance configuration for TensorFlow Lite inference.
  ///
  /// By default, auto mode selects the optimal delegate per platform:
  /// - iOS: Metal GPU delegate
  /// - Android/macOS/Linux/Windows: XNNPACK (2-5x SIMD acceleration)
  final PerformanceConfig performanceConfig;

  /// Optional override of [performanceConfig] for the landmark stage alone.
  /// See CatDetector.landmarkPerformanceConfig for the measurements behind this.
  final PerformanceConfig? landmarkPerformanceConfig;

  /// The config the landmark stage actually runs with.
  ///
  /// The landmark graph is exported with static shapes and an unfused deconv
  /// ReLU so every GPU backend can claim it. XNNPACK also claims the deconv
  /// region, but with a kernel slower than TFLite's built-in ruy one, so on
  /// this graph XNNPACK is 2x slower than bare CPU and 15x slower than GPU
  /// (macOS M4 Max, 57.4ms / 32.2ms / 3.6ms). Auto mode resolves to XNNPACK
  /// everywhere except iOS, so the landmark stage defaults to GPU instead.
  /// On platforms without a GPU delegate this falls through to bare CPU,
  /// which is the correct second choice for this graph. Android has had no
  /// Interpreter GPU delegate since flutter_litert 4.0.0: there
  /// [PerformanceConfig.gpu] prints a warning and runs XNNPACK, so Android
  /// asks for [PerformanceConfig.xnnpack] directly, the same runtime without
  /// the warning. Bare CPU was only measured on macOS.
  PerformanceConfig get effectiveLandmarkConfig =>
      landmarkPerformanceConfig ??
      (Platform.isAndroid
          ? const PerformanceConfig.xnnpack()
          : const PerformanceConfig.gpu());

  /// Minimum species-classifier confidence a detection must reach to be
  /// returned. `0.0` disables the check, which is the default.
  ///
  /// Left off by default because the value is not comparable between the
  /// sibling packages. The classifier is a 1000-class ImageNet model and this
  /// is the softmax probability of a single class, so probability mass splits
  /// across however many classes the species occupies: 7 for cats but 125 for
  /// the sibling dog package. A threshold tuned on one would reject genuine
  /// detections in the other. Tune it against your own imagery.
  final double minSpeciesConfidence;

  /// Whether [species] names an animal this package is meant to return.
  ///
  /// True for the domestic 'cat' block and for the near-miss 'wildcat'
  /// block (cougar and lynx), whose members are most often a
  /// domestic cat the classifier placed on a neighbouring class. Everything
  /// else, including `unknown_animal`, is rejected.
  static bool _isTargetSpecies(String? species) =>
      species == 'cat' || species == 'wildcat';

  bool _isInitialized = false;

  /// Creates a cat detector with the specified configuration.
  CatDetectorCore({
    this.mode = CatDetectionMode.full,
    this.poseModel = AnimalPoseModel.rtmpose,
    this.landmarkModel = CatLandmarkModel.full,
    this.cropMargin = 0.20,
    this.detThreshold = 0.5,
    this.interpreterPoolSize = 1,
    this.performanceConfig = const PerformanceConfig(),
    this.landmarkPerformanceConfig,
    this.minSpeciesConfidence = 0.0,
  });

  /// Initializes the detector from pre-loaded model bytes.
  ///
  /// Called by the worker isolate that [CatDetector] spawns. All model bytes
  /// are loaded on the main isolate (see `CatModels`) and transferred in,
  /// since `rootBundle` is not available here.
  Future<void> initializeFromBuffers({
    Uint8List? localizerBytes,
    Uint8List? landmarkBytes,
    Uint8List? bodyDetectorBytes,
    Uint8List? classifierBytes,
    String? speciesMappingJson,
    Uint8List? poseModelBytes,
    bool useIsolateInterpreter = true,
    bool useCompiledModel = true,
    Set<Accelerator> accelerators = const {Accelerator.gpu, Accelerator.cpu},
    Precision precision = Precision.fp32,
  }) async {
    if (_isInitialized) {
      await dispose();
    }

    final bool needsBody =
        mode == CatDetectionMode.full || mode == CatDetectionMode.poseOnly;
    final bool needsFace =
        mode == CatDetectionMode.full || mode == CatDetectionMode.faceOnly;

    if (needsBody) {
      if (bodyDetectorBytes == null) {
        throw ArgumentError(
          'bodyDetectorBytes is required for full/poseOnly mode',
        );
      }
      if (classifierBytes == null) {
        throw ArgumentError(
          'classifierBytes is required for full/poseOnly mode',
        );
      }
      if (speciesMappingJson == null) {
        throw ArgumentError(
          'speciesMappingJson is required for full/poseOnly mode',
        );
      }
      if (poseModelBytes == null) {
        throw ArgumentError(
          'poseModelBytes is required for full/poseOnly mode',
        );
      }

      _animalDetector = AnimalDetectorCore(
        poseModel: poseModel,
        enablePose: true,
        cropMargin: cropMargin,
        detThreshold: detThreshold,
        performanceConfig: performanceConfig,
      );
      await _animalDetector!.initializeFromBuffers(
        bodyDetectorBytes: bodyDetectorBytes,
        classifierBytes: classifierBytes,
        speciesMappingJson: speciesMappingJson,
        poseModelBytes: poseModelBytes,
        useIsolateInterpreter: useIsolateInterpreter,
        useCompiledModel: useCompiledModel,
        accelerators: accelerators,
        precision: precision,
      );
    }

    if (needsFace) {
      if (localizerBytes == null) {
        throw ArgumentError(
          'localizerBytes is required for full/faceOnly mode',
        );
      }
      if (landmarkBytes == null) {
        throw ArgumentError('landmarkBytes is required for full/faceOnly mode');
      }

      _localizer = FaceLocalizerModel(
        inputSize: 224,
        modelPath: catFaceLocalizerModelFile,
      );
      if (useCompiledModel) {
        try {
          await _localizer!.initCompiledFromBuffer(
            localizerBytes,
            accelerators: accelerators,
            precision: precision,
          );
        } catch (error) {
          debugPrint(
            'Cat face localizer CompiledModel rejected; using Interpreter: '
            '$error',
          );
          _localizer!.dispose();
          _localizer = FaceLocalizerModel(
            inputSize: 224,
            modelPath: catFaceLocalizerModelFile,
          );
          await _localizer!.initializeFromBuffer(
            localizerBytes,
            performanceConfig,
            useIsolateInterpreter: useIsolateInterpreter,
          );
        }
      } else {
        await _localizer!.initializeFromBuffer(
          localizerBytes,
          performanceConfig,
          useIsolateInterpreter: useIsolateInterpreter,
        );
      }

      _lm = LandmarkModelRunnerBase(
        inputSize: _landmarkInputSize,
        numLandmarks: numCatLandmarks,
        modelPath: catLandmarkModelFile(landmarkModel),
        poolSize: interpreterPoolSize,
      );
      if (useCompiledModel) {
        try {
          await _lm!.initializeCompiledFromBuffer(
            landmarkBytes,
            accelerators: accelerators,
            precision: precision,
          );
        } catch (error) {
          debugPrint(
            'Cat face landmarks CompiledModel rejected; using Interpreter: '
            '$error',
          );
          _lm!.dispose();
          _lm = LandmarkModelRunnerBase(
            inputSize: _landmarkInputSize,
            numLandmarks: numCatLandmarks,
            modelPath: catLandmarkModelFile(landmarkModel),
            poolSize: interpreterPoolSize,
          );
          await _lm!.initializeFromBuffer(
            landmarkBytes,
            effectiveLandmarkConfig,
            useIsolateInterpreter: useIsolateInterpreter,
          );
        }
      } else {
        await _lm!.initializeFromBuffer(
          landmarkBytes,
          effectiveLandmarkConfig,
          useIsolateInterpreter: useIsolateInterpreter,
        );
      }
    }

    _isInitialized = true;
  }

  /// Returns true if the detector has been initialized and is ready to use.
  bool get isInitialized => _isInitialized;

  /// Releases all resources used by the detector.
  Future<void> dispose() async {
    await _animalDetector?.dispose();
    _localizer?.dispose();
    _lm?.dispose();
    _animalDetector = null;
    _localizer = null;
    _lm = null;
    _isInitialized = false;
  }

  /// Detects cats in an image from raw bytes.
  ///
  /// Returns an empty list when the bytes cannot be decoded or no cats are found.
  /// An error from the models is thrown.
  Future<List<Cat>> detect(Uint8List imageBytes) async {
    if (!_isInitialized) {
      throw StateError('CatDetector not initialized. Call initialize() first.');
    }
    // Only a failed decode means "no image, so no cats". An error from the
    // models must reach the caller: an empty list would look like a real answer.
    final cv.Mat mat;
    try {
      mat = cv.imdecode(imageBytes, cv.IMREAD_COLOR);
    } catch (_) {
      return <Cat>[];
    }
    try {
      if (mat.isEmpty) return <Cat>[];
      return await detectFromMat(
        mat,
        imageWidth: mat.cols,
        imageHeight: mat.rows,
      );
    } finally {
      mat.dispose();
    }
  }

  /// Detects cats in an OpenCV Mat image.
  Future<List<Cat>> detectFromMat(
    cv.Mat image, {
    required int imageWidth,
    required int imageHeight,
  }) async {
    if (!_isInitialized) {
      throw StateError('CatDetector not initialized. Call initialize() first.');
    }

    if (mode == CatDetectionMode.faceOnly) {
      return _detectFaceOnly(image, imageWidth, imageHeight);
    }

    return _detectWithBody(image, imageWidth, imageHeight);
  }

  /// Pipeline for [CatDetectionMode.faceOnly].
  ///
  /// Runs the face localizer directly on the whole image, then the landmark
  /// model on the box it returns. No SSD, species classifier or body pose, so
  /// the returned [Cat] has no species, breed or pose, and its bounding box is
  /// the face rather than the body.
  Future<List<Cat>> _detectFaceOnly(
    cv.Mat image,
    int imageWidth,
    int imageHeight,
  ) async {
    final BoundingBox? bbox = await _localizer!.detect(image);
    if (bbox == null) return <Cat>[];

    final CatFace face = await _runFaceLandmarks(
      image,
      bbox,
      imageWidth,
      imageHeight,
    );

    return [
      Cat(
        boundingBox: bbox,
        score: 1.0,
        face: face,
        imageWidth: imageWidth,
        imageHeight: imageHeight,
      ),
    ];
  }

  /// Pipeline for [CatDetectionMode.full] and [CatDetectionMode.poseOnly].
  ///
  /// Uses [AnimalDetector] for SSD detection, species classification, and pose
  /// estimation, then runs face landmarks on each detected cat.
  Future<List<Cat>> _detectWithBody(
    cv.Mat image,
    int imageWidth,
    int imageHeight,
  ) async {
    final animals = await _animalDetector!.detectFromMat(
      image,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
    );
    if (animals.isEmpty) return <Cat>[];

    final cats = <Cat>[];

    for (int i = 0; i < animals.length; i++) {
      final animal = animals[i];

      // Species gate. The package ships a mapping in which only the 'cat'
      // block and the near-miss 'wildcat' block resolve to a species; every
      // other ImageNet class becomes 'unknown_animal'. Anything that is not a
      // cat is dropped rather than returned with a null face, because a
      // `Cat` that is not a cat would break the guarantee its own type
      // makes. Callers who want every animal regardless of species should use
      // animal_detection directly.
      if (!_isTargetSpecies(animal.species)) continue;
      if (minSpeciesConfidence > 0.0 &&
          animal.speciesConfidence != null &&
          animal.speciesConfidence! < minSpeciesConfidence) {
        continue;
      }

      CatFace? face;

      if (mode == CatDetectionMode.full) {
        final (cx1, cy1, cx2, cy2) = ImageUtils.expandBox(
          animal.boundingBox.left,
          animal.boundingBox.top,
          animal.boundingBox.right,
          animal.boundingBox.bottom,
          cropMargin,
          imageWidth,
          imageHeight,
        );

        final int cropW = cx2 - cx1;
        final int cropH = cy2 - cy1;
        if (cropW >= 1 && cropH >= 1) {
          final expandedCrop = image.region(cv.Rect(cx1, cy1, cropW, cropH));
          try {
            final BoundingBox? faceBboxInCrop = await _localizer!.detect(
              expandedCrop,
            );

            if (faceBboxInCrop != null) {
              final faceBboxInImage = BoundingBox.ltrb(
                faceBboxInCrop.left + cx1,
                faceBboxInCrop.top + cy1,
                faceBboxInCrop.right + cx1,
                faceBboxInCrop.bottom + cy1,
              );

              face = await _runFaceLandmarks(
                image,
                faceBboxInImage,
                imageWidth,
                imageHeight,
              );
            }
          } finally {
            expandedCrop.dispose();
          }
        }
      }

      cats.add(
        Cat(
          boundingBox: animal.boundingBox,
          score: animal.score,
          species: animal.species,
          // Null for the near-miss block: the most likely explanation is a
          // domestic cat the classifier placed on a neighbouring class, so
          // the label would name an animal this is probably not.
          breed: animal.species == 'cat' ? animal.breed : null,
          speciesConfidence: animal.speciesConfidence,
          face: face,
          pose: animal.pose,
          imageWidth: imageWidth,
          imageHeight: imageHeight,
        ),
      );
    }

    return cats;
  }

  /// Crops the face region from [image] using [faceBbox] and runs landmark estimation.
  Future<CatFace> _runFaceLandmarks(
    cv.Mat image,
    BoundingBox faceBbox,
    int imageWidth,
    int imageHeight,
  ) async {
    final int cropSize = _lm!.inputSize;

    final (faceCrop, meta) = ImageUtils.cropAndResize(
      image,
      faceBbox,
      cropMargin,
      cropSize,
    );

    final List<CatLandmark> landmarks;
    try {
      final coords = await _lm!.predictRaw(faceCrop, meta);
      landmarks = [
        for (int i = 0; i < coords.length; i++)
          CatLandmark(
            type: CatLandmarkType.values[i],
            x: coords[i].$1,
            y: coords[i].$2,
          ),
      ];
    } finally {
      faceCrop.dispose();
    }

    return CatFace(boundingBox: faceBbox, landmarks: landmarks);
  }
}
