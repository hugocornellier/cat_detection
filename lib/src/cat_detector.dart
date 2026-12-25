import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_litert/native.dart';
import 'package:opencv_dart/opencv_dart.dart' as cv;
// animal_detection's model loading names are hidden: this package has its own
// copies (CatModels covers the animal_detection files it uses).
import 'package:animal_detection/animal_detection.dart'
    hide
        AnimalModelException,
        AnimalModels,
        ModelAttempt,
        ModelDownloadProgress,
        ModelDownloadProgressCallback,
        ModelErrorReason,
        ModelException,
        ModelFile,
        ModelHost;

import 'cat_model_files.dart';
import 'image_check.dart';
import 'model_loading/cat_detection_models.dart';
import 'model_notice.dart';
import 'types.dart';
import 'isolate/cat_detector_core.dart';

/// Startup payload for the detection isolate.
///
/// Model bytes travel as [TransferableTypedData] so ownership moves to the
/// worker isolate without copying (~70MB of weights in the default config).
class _IsolateStartupData {
  final SendPort sendPort;

  // Face pipeline
  final TransferableTypedData? localizerBytes;
  final TransferableTypedData? landmarkBytes;

  // Body pipeline
  final TransferableTypedData? bodyDetectorBytes;
  final TransferableTypedData? classifierBytes;
  final String? speciesMappingJson;
  final TransferableTypedData? poseModelBytes;
  final String poseModelName;

  // Configuration
  final String modeName;
  final String landmarkModelName;
  final double cropMargin;
  final double detThreshold;
  final int interpreterPoolSize;
  final String performanceModeName;
  final int? numThreads;
  // Null means the landmark stage follows performanceModeName. PerformanceConfig
  // is not sendable across an isolate boundary, so it travels as a mode name plus
  // a thread count, the same way the pipeline-wide config does.
  final String? landmarkPerformanceModeName;
  final int? landmarkNumThreads;
  final double minSpeciesConfidence;
  final bool useCompiledModel;
  final List<int> acceleratorIndices;
  final int precisionIndex;

  const _IsolateStartupData({
    required this.sendPort,
    this.minSpeciesConfidence = 0.0,
    this.localizerBytes,
    this.landmarkBytes,
    this.bodyDetectorBytes,
    this.classifierBytes,
    this.speciesMappingJson,
    this.poseModelBytes,
    required this.poseModelName,
    required this.modeName,
    required this.landmarkModelName,
    required this.cropMargin,
    required this.detThreshold,
    required this.interpreterPoolSize,
    required this.performanceModeName,
    this.numThreads,
    this.landmarkPerformanceModeName,
    this.landmarkNumThreads,
    required this.useCompiledModel,
    required this.acceleratorIndices,
    required this.precisionIndex,
  });
}

/// On-device cat detection using a unified multi-stage TensorFlow Lite pipeline.
///
/// Inference runs in a background isolate that this class owns, so the pipeline
/// never blocks the UI thread. Model files are loaded on the main isolate
/// (from where [CatModels] says) and transferred into the worker during
/// [initialize].
///
/// Supports three modes:
/// - [CatDetectionMode.full]: SSD body detection + species classification +
///   body pose estimation + face landmarks.
/// - [CatDetectionMode.poseOnly]: Body detection + species + body pose only.
/// - [CatDetectionMode.faceOnly]: Face localizer + face landmarks, no SSD stage.
///
/// Usage:
/// ```dart
/// // First, in the app folder: dart run cat_detection:download_models
/// // (bundles the model files your code uses; see the README).
/// final detector = CatDetector(mode: CatDetectionMode.full);
/// await detector.initialize(); // = models: CatModels.bundled()
/// final cats = await detector.detect(imageBytes);
/// await detector.dispose();
/// ```
class CatDetector {
  static const String _packageVersion = '3.0.0';
  static const String _pipelineVersion = 'pipeline_v3';

  /// Version key for the default cat detection pipeline.
  ///
  /// Downstream caches can use this to invalidate stored detections when model
  /// weights, preprocessing, post-processing, thresholds, or coordinate
  /// conventions change.
  static const String modelVersion =
      'cat_detection:$_packageVersion:mode=full:poseModel=rtmpose:'
      'landmarkModel=full:$_pipelineVersion';

  /// Builds a version key for a specific cat detector configuration.
  static String modelVersionFor({
    CatDetectionMode mode = CatDetectionMode.full,
    AnimalPoseModel poseModel = AnimalPoseModel.rtmpose,
    CatLandmarkModel landmarkModel = CatLandmarkModel.full,
  }) {
    return 'cat_detection:$_packageVersion:mode=${mode.name}:'
        'poseModel=${poseModel.name}:landmarkModel=${landmarkModel.name}:'
        '$_pipelineVersion';
  }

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

  /// Optional override of [performanceConfig] for the face landmark stage alone.
  ///
  /// Null does not mean [performanceConfig]: the landmark stage then asks for
  /// [PerformanceConfig.gpu] on iOS and macOS (bare CPU on Linux and Windows,
  /// which have no Interpreter GPU delegate) and for
  /// [PerformanceConfig.xnnpack] on Android. This only applies when the stage
  /// runs on the Interpreter; CompiledModel uses its own accelerators.
  ///
  /// This exists because the best delegate genuinely differs per stage, and a
  /// single pipeline-wide setting cannot express that. Measured on macOS arm64
  /// (M4 Max) with flutter_litert 3.7.0, XNNPACK versus the Metal GPU delegate:
  ///
  /// | stage | XNNPACK | Metal |
  /// |---|---|---|
  /// | ssdlite | 4.42 ms | 5.87 ms |
  /// | species classifier | 1.25 ms | interpreter creation fails |
  /// | rtmpose_s | 7.82 ms | 10.85 ms, and output deviates by 2.6e-01 |
  /// | face localizer | 8.65 ms | interpreter creation fails |
  /// | cat face landmarks | 26.40 ms | 5.02 ms |
  ///
  /// So GPU is a large win for the landmark stage and a loss or a hard failure
  /// everywhere else. Setting [performanceConfig] to [PerformanceMode.gpu]
  /// pipeline-wide would throw during [initialize].
  ///
  /// The 5.02 ms figure requires a landmark asset whose `TRANSPOSE_CONV` ops
  /// carry no fused activation, because the GPU delegate supports that op only
  /// to version 3 and a fused activation forces version 4. The asset bundled
  /// today does carry one, so it fails GPU interpreter creation and this
  /// override will not help it yet. It is wired up now so the routing exists
  /// once a compatible asset ships.
  ///
  /// Only macOS has been measured. iOS resolves Metal from a different binary,
  /// and Android has had no Interpreter GPU delegate since flutter_litert 4.0.0
  /// ([PerformanceConfig.gpu] runs XNNPACK there), so verify on device before
  /// setting this in production.
  final PerformanceConfig? landmarkPerformanceConfig;

  /// Minimum species-classifier confidence a detection must reach to be
  /// returned, in `full` and `poseOnly` modes. `0.0`, the default, disables it.
  ///
  /// This is a second, optional filter on top of the species gate, which always
  /// applies: a detection whose species is not a cat is dropped regardless of
  /// this value. Raise it when the classifier is confidently wrong rather than
  /// merely wrong, which most often happens on people, since the underlying
  /// 1000-class ImageNet model has no person category and must assign every
  /// crop to some animal or object class.
  ///
  /// Not comparable with the sibling dog_detection package's value: this is a
  /// single class's softmax probability, and probability mass splits across the
  /// classes a species occupies. Tune it against your own imagery.
  ///
  /// Has no effect in `faceOnly` mode, which never runs the classifier.
  final double minSpeciesConfidence;

  _CatDetectorWorker? _worker;

  /// Creates and initializes a cat detector in one step.
  ///
  /// [models] says where the model files come from; see [initialize].
  static Future<CatDetector> create({
    CatDetectionMode mode = CatDetectionMode.full,
    AnimalPoseModel poseModel = AnimalPoseModel.rtmpose,
    CatLandmarkModel landmarkModel = CatLandmarkModel.full,
    double cropMargin = 0.20,
    double detThreshold = 0.5,
    int interpreterPoolSize = 1,
    PerformanceConfig performanceConfig = const PerformanceConfig(),
    PerformanceConfig? landmarkPerformanceConfig,
    double minSpeciesConfidence = 0.0,
    CatModels? models,
    bool useCompiledModel = true,
    Set<Accelerator> accelerators = const {Accelerator.gpu, Accelerator.cpu},
    Precision precision = Precision.fp32,
  }) async {
    final detector = CatDetector(
      mode: mode,
      poseModel: poseModel,
      landmarkModel: landmarkModel,
      cropMargin: cropMargin,
      detThreshold: detThreshold,
      interpreterPoolSize: interpreterPoolSize,
      performanceConfig: performanceConfig,
      landmarkPerformanceConfig: landmarkPerformanceConfig,
      minSpeciesConfidence: minSpeciesConfidence,
    );
    await detector.initialize(
      models: models,
      useCompiledModel: useCompiledModel,
      accelerators: accelerators,
      precision: precision,
    );
    return detector;
  }

  /// Creates a cat detector with the specified configuration.
  CatDetector({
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

  /// Returns true if the detector has been initialized and is ready to use.
  bool get isReady => _worker?.isReady ?? false;

  /// Returns true if the detector has been initialized and is ready to use.
  bool get isInitialized => isReady;

  /// Model files a detector with these settings loads: the cat face localizer
  /// and face landmark model in `full` and `faceOnly` modes, plus
  /// animal_detection's body detector, species classifier and the pose model
  /// of [poseModel] in `full` and `poseOnly` modes. Use it to choose what to
  /// bundle (`dart run cat_detection:download_models --models ...`), or with
  /// [CatModels.missing] and [CatModels.download] to download them ahead of
  /// time with progress.
  static List<String> modelFilesFor({
    CatDetectionMode mode = CatDetectionMode.full,
    AnimalPoseModel poseModel = AnimalPoseModel.rtmpose,
    CatLandmarkModel landmarkModel = CatLandmarkModel.full,
  }) => catModelFilesFor(
    mode: mode,
    poseModel: poseModel,
    landmarkModel: landmarkModel,
  );

  /// Loads the models and spawns the background detection isolate.
  ///
  /// Must be called before [detect] or [detectFromMat].
  ///
  /// [models] says where the model files come from; the default,
  /// [CatModels.bundled], reads the files the app bundled with
  /// `dart run cat_detection:download_models`. Use [CatModels.download] to
  /// download them at run time instead, or [CatModels.bundledThenDownload] or
  /// [CatModels.custom]. Only the files of this configuration
  /// ([modelFilesFor]) are loaded, including the animal_detection files of the
  /// body modes. A file that cannot be loaded throws a [CatModelException].
  ///
  /// The bytes are read on the calling isolate and transferred into the
  /// worker.
  ///
  /// [useCompiledModel] opts every active stage into LiteRT Next CompiledModel.
  /// It defaults on; pass false to keep every stage on the Interpreter.
  /// [accelerators] defaults to GPU with CPU fallback and [precision] defaults
  /// to fp32. Every compiled graph is numerically checked; an unsafe graph
  /// falls back stage-by-stage rather than returning corrupted detections.
  Future<void> initialize({
    CatModels? models,
    bool useCompiledModel = true,
    Set<Accelerator> accelerators = const {Accelerator.gpu, Accelerator.cpu},
    Precision precision = Precision.fp32,
  }) async {
    if (_worker != null) {
      await dispose();
    }

    registerCatModelNotice();
    final source = models ?? CatModels.bundled();
    final bool needsFace = catModeNeedsFace(mode);
    final bool needsBody = catModeNeedsBody(mode);

    // Only the files this configuration uses, loaded concurrently. The species
    // mapping is a data file bundled with this package: package-local rather
    // than animal_detection's, it maps only the cat block and the near-miss
    // block, so every other ImageNet class resolves to `unknown_animal` and is
    // dropped by the species gate.
    final files = modelFilesFor(
      mode: mode,
      poseModel: poseModel,
      landmarkModel: landmarkModel,
    );
    final results = await Future.wait<Object>([
      for (final file in files) source.load(file),
      if (needsBody) rootBundle.loadString(catSpeciesMappingAsset),
    ]);
    final bytes = <String, Uint8List>{
      for (var i = 0; i < files.length; i++) files[i]: results[i] as Uint8List,
    };
    TransferableTypedData? transferable(String file) {
      final data = bytes[file];
      return data == null ? null : TransferableTypedData.fromList([data]);
    }

    // Face pipeline
    final TransferableTypedData? localizerTtd = needsFace
        ? transferable(catFaceLocalizerModelFile)
        : null;
    final TransferableTypedData? landmarkTtd = needsFace
        ? transferable(catLandmarkModelFile(landmarkModel))
        : null;

    // Body pipeline (animal_detection's files)
    final animalFiles = AnimalDetector.modelFilesFor(poseModel: poseModel);
    final TransferableTypedData? bodyDetectorTtd = needsBody
        ? transferable(animalFiles[0])
        : null;
    final TransferableTypedData? classifierTtd = needsBody
        ? transferable(animalFiles[1])
        : null;
    final TransferableTypedData? poseModelTtd = needsBody
        ? transferable(animalFiles[2])
        : null;
    final String? speciesMappingJson = needsBody
        ? results[files.length] as String
        : null;

    final effectivePoolSize =
        (useCompiledModel ||
            (landmarkPerformanceConfig ?? performanceConfig).mode ==
                PerformanceMode.disabled)
        ? interpreterPoolSize
        : 1;

    final worker = _CatDetectorWorker();
    try {
      await worker.initialize(
        startupData: (SendPort sendPort) => _IsolateStartupData(
          sendPort: sendPort,
          localizerBytes: localizerTtd,
          landmarkBytes: landmarkTtd,
          bodyDetectorBytes: bodyDetectorTtd,
          classifierBytes: classifierTtd,
          speciesMappingJson: speciesMappingJson,
          poseModelBytes: poseModelTtd,
          poseModelName: poseModel.name,
          modeName: mode.name,
          landmarkModelName: landmarkModel.name,
          cropMargin: cropMargin,
          detThreshold: detThreshold,
          interpreterPoolSize: effectivePoolSize,
          performanceModeName: performanceConfig.mode.name,
          numThreads: performanceConfig.numThreads,
          landmarkPerformanceModeName: landmarkPerformanceConfig?.mode.name,
          landmarkNumThreads: landmarkPerformanceConfig?.numThreads,
          minSpeciesConfidence: minSpeciesConfidence,
          useCompiledModel: useCompiledModel,
          acceleratorIndices: accelerators.map((a) => a.index).toList(),
          precisionIndex: precision.index,
        ),
      );
    } catch (_) {
      await worker.dispose();
      rethrow;
    }
    _worker = worker;
  }

  /// Detects cats in an encoded image (JPEG, PNG, etc.).
  ///
  /// Decoding and inference both happen in the background isolate.
  ///
  /// Returns an empty list when no cats are found. Throws a [StateError] when the
  /// bytes cannot be decoded as an image, or when the image is too small or too
  /// thin (a side under 2 pixels, or one side over 400 times the other). An
  /// error from the models is thrown, not hidden.
  ///
  /// Throws [StateError] if called before [initialize].
  Future<List<Cat>> detect(Uint8List imageBytes) async {
    final worker = _requireWorker();
    final result = await worker.sendRequest<List<dynamic>>('detect', {
      'bytes': TransferableTypedData.fromList([imageBytes]),
    });
    return _deserializeCats(result);
  }

  /// Detects cats in a pre-decoded [cv.Mat].
  ///
  /// The raw pixel data is transferred to the isolate using zero-copy
  /// [TransferableTypedData]. The supplied Mat is NOT disposed by this method.
  ///
  /// [imageWidth] and [imageHeight] default to the Mat's own dimensions and only
  /// need to be passed when they differ.
  ///
  /// Throws [StateError] if called before [initialize].
  ///
  /// Accepts a non-continuous Mat, such as the view `mat.region(...)` returns.
  /// `Mat.data` ignores row stride, so such a Mat is packed into a continuous
  /// copy before its bytes are read; passing a cropped view is safe and needs
  /// no `.clone()` at the call site. The supplied Mat is left untouched.
  ///
  Future<List<Cat>> detectFromMat(
    cv.Mat image, {
    int? imageWidth,
    int? imageHeight,
  }) async {
    final worker = _requireWorker();
    checkImageSize(image.cols, image.rows);
    checkImageSize(imageWidth ?? image.cols, imageHeight ?? image.rows);
    // Mat.data ignores row stride, so a non-continuous Mat (e.g. an ROI view
    // from region()) would ship scrambled pixels. Pack it into a continuous
    // copy first; TransferableTypedData.fromList copies the bytes
    // synchronously, so the clone can be disposed immediately after.
    final cv.Mat src = image.isContinuous ? image : image.clone();
    final result = await worker.sendRequest<List<dynamic>>('detectMat', {
      'bytes': TransferableTypedData.fromList([src.data]),
      'width': imageWidth ?? src.cols,
      'height': imageHeight ?? src.rows,
      'matType': src.type.value,
    });
    if (!identical(src, image)) src.dispose();
    return _deserializeCats(result);
  }

  /// Detects cats directly from a camera frame prepared by flutter_litert.
  ///
  /// Throws a [StateError] when the frame is too small or too thin, or when
  /// scaling it down to [maxDim] would make it so.
  Future<List<Cat>> detectFromCameraFrame(
    CameraFrame frame, {
    int? maxDim,
  }) async {
    final worker = _requireWorker();
    checkFrameSize(frame, maxDim);
    final result = await worker.sendRequest<List<dynamic>>(
      'detectCameraFrame',
      cameraFrameRpcFields(frame, {'maxDim': maxDim}),
    );
    return _deserializeCats(result);
  }

  /// Convenience wrapper accepting a package:camera `CameraImage`-shaped
  /// object without taking a hard dependency on package:camera.
  ///
  /// [isBgra] selects BGRA vs. RGBA for the desktop single-plane path; ignored
  /// for YUV input (Android/iOS). When omitted, the byte order is read from the
  /// frame's `format.raw`: `'BGRA'` (camera_desktop 2.x on every desktop
  /// platform) or 1111970369 (camera_avfoundation on iOS) selects BGRA, and
  /// `'RGBA'` (camera_desktop 1.x on Linux and Windows) or `'rgba8888'`
  /// (camera_web) selects RGBA. Any other value falls back to BGRA on macOS
  /// and RGBA elsewhere. Only pass this explicitly if you are using a
  /// non-standard camera plugin that delivers a different format.
  Future<List<Cat>> detectFromCameraImage(
    Object cameraImage, {
    CameraFrameRotation? rotation,
    bool? isBgra,
    int? maxDim,
  }) async {
    _requireWorker();
    final frame = prepareCameraFrameFromImage(
      cameraImage,
      rotation: rotation,
      isBgra: isBgra,
    );
    if (frame == null) return const <Cat>[];
    return detectFromCameraFrame(frame, maxDim: maxDim);
  }

  /// Releases the background isolate and all native model resources.
  ///
  /// After disposing, call [initialize] again before detecting.
  Future<void> dispose() async {
    final worker = _worker;
    _worker = null;
    if (worker == null) return;

    // Graceful shutdown: sends 'dispose' as an RPC and awaits the ack before
    // force-killing the isolate, so it can free its native TFLite interpreters
    // instead of being reaped mid-cleanup by Isolate.kill(priority: immediate).
    await worker.disposeGracefully();
  }

  _CatDetectorWorker _requireWorker() {
    final worker = _worker;
    if (worker == null || !worker.isReady) {
      throw StateError('CatDetector not initialized. Call initialize() first.');
    }
    return worker;
  }

  List<Cat> _deserializeCats(List<dynamic> result) => result
      .map((map) => Cat.fromMap(Map<String, dynamic>.from(map as Map)))
      .toList();

  /// Reconstructs a [cv.Mat] from raw bytes WITHOUT the boxed, double-copy
  /// `cv.Mat.fromList` path (it takes a `List<num>`, boxing every byte and
  /// copying twice, ~100x slower for full frames). Allocates once with
  /// `Mat.create` and bulk-copies into the Mat's contiguous native data view.
  static cv.Mat _matFromBytes(
    int rows,
    int cols,
    cv.MatType type,
    Uint8List bytes,
  ) {
    final mat = cv.Mat.create(rows: rows, cols: cols, type: type);
    mat.data.setRange(0, bytes.length, bytes);
    return mat;
  }

  /// Isolate entry point: builds a [CatDetectorCore] from the transferred model
  /// bytes, then serves detection requests.
  ///
  /// Sends its [SendPort] back to the main isolate on success, or an error map
  /// on failure.
  @pragma('vm:entry-point')
  static void _isolateEntry(_IsolateStartupData data) async {
    final SendPort mainSendPort = data.sendPort;
    final ReceivePort workerReceivePort = ReceivePort();

    CatDetectorCore? detector;

    try {
      final localizerBytes = data.localizerBytes?.materialize().asUint8List();
      final landmarkBytes = data.landmarkBytes?.materialize().asUint8List();

      final bodyDetectorBytes = data.bodyDetectorBytes
          ?.materialize()
          .asUint8List();
      final classifierBytes = data.classifierBytes?.materialize().asUint8List();
      final poseModelBytes = data.poseModelBytes?.materialize().asUint8List();

      final mode = CatDetectionMode.values.firstWhere(
        (m) => m.name == data.modeName,
      );
      final poseModel = AnimalPoseModel.values.firstWhere(
        (m) => m.name == data.poseModelName,
      );
      final landmarkModel = CatLandmarkModel.values.firstWhere(
        (m) => m.name == data.landmarkModelName,
      );
      final performanceMode = PerformanceMode.values.firstWhere(
        (m) => m.name == data.performanceModeName,
      );
      final landmarkMode = data.landmarkPerformanceModeName == null
          ? null
          : PerformanceMode.values.firstWhere(
              (m) => m.name == data.landmarkPerformanceModeName,
            );

      detector = CatDetectorCore(
        mode: mode,
        poseModel: poseModel,
        landmarkModel: landmarkModel,
        cropMargin: data.cropMargin,
        detThreshold: data.detThreshold,
        interpreterPoolSize: data.interpreterPoolSize,
        performanceConfig: PerformanceConfig(
          mode: performanceMode,
          numThreads: data.numThreads,
        ),
        minSpeciesConfidence: data.minSpeciesConfidence,
        landmarkPerformanceConfig: landmarkMode == null
            ? null
            : PerformanceConfig(
                mode: landmarkMode,
                numThreads: data.landmarkNumThreads,
              ),
      );

      await detector.initializeFromBuffers(
        localizerBytes: localizerBytes,
        landmarkBytes: landmarkBytes,
        bodyDetectorBytes: bodyDetectorBytes,
        classifierBytes: classifierBytes,
        speciesMappingJson: data.speciesMappingJson,
        poseModelBytes: poseModelBytes,
        useIsolateInterpreter: false,
        useCompiledModel: data.useCompiledModel,
        accelerators: data.acceleratorIndices
            .map((index) => Accelerator.values[index])
            .toSet(),
        precision: Precision.values[data.precisionIndex],
      );

      mainSendPort.send(workerReceivePort.sendPort);
    } catch (e, st) {
      mainSendPort.send({
        'error': 'Cat detection isolate initialization failed: $e\n$st',
      });
      return;
    }

    workerReceivePort.listen((message) async {
      if (message is! Map) return;

      final int? id = message['id'] as int?;
      final String? op = message['op'] as String?;

      if (id == null || op == null) return;

      try {
        switch (op) {
          case 'detect':
            if (detector == null || !detector!.isInitialized) {
              mainSendPort.send({
                'id': id,
                'error': 'CatDetector not initialized in isolate',
              });
              return;
            }

            final ByteBuffer bb = (message['bytes'] as TransferableTypedData)
                .materialize();
            final cats = await detector!.detect(bb.asUint8List());

            mainSendPort.send({
              'id': id,
              'result': cats.map((c) => c.toMap()).toList(),
            });

          case 'detectMat':
            if (detector == null || !detector!.isInitialized) {
              mainSendPort.send({
                'id': id,
                'error': 'CatDetector not initialized in isolate',
              });
              return;
            }

            final ByteBuffer bb = (message['bytes'] as TransferableTypedData)
                .materialize();
            final int width = message['width'] as int;
            final int height = message['height'] as int;
            final matType = cv.MatType(message['matType'] as int);
            final mat = _matFromBytes(height, width, matType, bb.asUint8List());

            try {
              final cats = await detector!.detectFromMat(
                mat,
                imageWidth: width,
                imageHeight: height,
              );
              mainSendPort.send({
                'id': id,
                'result': cats.map((c) => c.toMap()).toList(),
              });
            } finally {
              mat.dispose();
            }

          case 'detectCameraFrame':
            if (detector == null || !detector!.isInitialized) {
              mainSendPort.send({
                'id': id,
                'error': 'CatDetector not initialized in isolate',
              });
              return;
            }
            final bytes = (message['bytes'] as TransferableTypedData)
                .materialize()
                .asUint8List();
            final frame = cameraFrameFromRpcMessage(message, bytes);
            final mat = ImageUtils.cameraFrameToBgrMat(
              frame,
              maxDim: message['maxDim'] as int?,
            );
            try {
              final cats = await detector!.detectFromMat(
                mat,
                imageWidth: mat.cols,
                imageHeight: mat.rows,
              );
              mainSendPort.send({
                'id': id,
                'result': cats.map((cat) => cat.toMap()).toList(),
              });
            } finally {
              mat.dispose();
            }

          case 'dispose':
            await detector?.dispose();
            detector = null;
            mainSendPort.send({'id': id, 'result': true});
            workerReceivePort.close();
        }
      } catch (e, st) {
        mainSendPort.send({'id': id, 'error': '$e\n$st'});
      }
    });
  }
}

/// Owns the detection isolate and its RPC channel.
class _CatDetectorWorker extends IsolateWorkerBase {
  @override
  String get workerDisposeOp => 'dispose';

  Future<void> initialize({
    required _IsolateStartupData Function(SendPort sendPort) startupData,
  }) async {
    await initWorker(
      (sendPort) => Isolate.spawn(
        CatDetector._isolateEntry,
        startupData(sendPort),
        debugName: 'CatDetector',
      ),
      timeout: const Duration(seconds: 60),
      timeoutMessage: 'Cat detection isolate initialization timed out',
    );
  }
}
