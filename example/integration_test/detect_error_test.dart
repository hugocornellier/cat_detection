// A model error during detect() must reach the caller. It used to come back as
// an empty list, which looks the same as "nothing in this picture".

import 'package:cat_detection/cat_detection.dart';
// ignore: implementation_imports
import 'package:cat_detection/src/isolate/cat_detector_core.dart';
// ignore: implementation_imports
import 'package:cat_detection/src/cat_model_files.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:opencv_dart/opencv_dart.dart' as cv;

class _FailingCore extends CatDetectorCore {
  _FailingCore() : super(mode: CatDetectionMode.faceOnly);

  @override
  Future<List<Cat>> detectFromMat(
    cv.Mat image, {
    required int imageWidth,
    required int imageHeight,
  }) async => throw StateError('the model failed');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('detect() reports a model error, not "no cats"', (_) async {
    final photo = await rootBundle.load('integration_test/test_images/cat.jpg');
    final core = _FailingCore();
    final models = CatModels.bundled();
    await core.initializeFromBuffers(
      localizerBytes: await models.load(catFaceLocalizerModelFile),
      landmarkBytes: await models.load(
        catLandmarkModelFile(CatLandmarkModel.full),
      ),
      useIsolateInterpreter: false,
      useCompiledModel: false,
    );
    addTearDown(core.dispose);

    await expectLater(
      core.detect(photo.buffer.asUint8List()),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'the model failed',
        ),
      ),
    );
  });

  // OpenCV and the models must never see an image they cannot use: an error
  // inside OpenCV ends the app on some Linux systems. Each case is its own test.
  group('unusable images', () {
    final detector = CatDetector(mode: CatDetectionMode.faceOnly);
    late Uint8List photo;

    setUpAll(() async {
      final file = await rootBundle.load(
        'integration_test/test_images/cat.jpg',
      );
      photo = file.buffer.asUint8List();
      await detector.initialize();
    });
    tearDownAll(detector.dispose);

    cv.Mat blank(int width, int height) =>
        cv.Mat.zeros(height, width, cv.MatType.CV_8UC3);

    Uint8List encoded(String type, int width, int height) {
      final mat = blank(width, height);
      final (_, bytes) = cv.imencode(type, mat);
      mat.dispose();
      return bytes;
    }

    Future<List<Cat>> detectMat(cv.Mat mat) => detector.detectFromMat(
      mat,
      imageWidth: mat.cols,
      imageHeight: mat.rows,
    );

    Future<List<Cat>> detectFrame(int width, int height, {int? maxDim}) =>
        detector.detectFromCameraFrame(
          CameraFrame(
            bytes: Uint8List(width * height * 4),
            width: width,
            height: height,
            strideCols: width,
            conversion: CameraFrameConversion.bgra2bgr,
          ),
          maxDim: maxDim,
        );

    Matcher throwsWith(String text) => throwsA(
      isA<StateError>().having((e) => e.message, 'message', contains(text)),
    );

    final undecodable = <String, Uint8List Function()>{
      'bytes that are no image': () => Uint8List.fromList([0, 1, 2, 3, 4, 5]),
      'a JPEG cut off in its header': () =>
          encoded('.jpg', 64, 64).sublist(0, 100),
      'a JPEG cut off halfway': () {
        final jpeg = encoded('.jpg', 640, 480);
        return jpeg.sublist(0, jpeg.length ~/ 2);
      },
      'empty bytes': () => Uint8List(0),
    };
    for (final MapEntry(key: name, value: bytes) in undecodable.entries) {
      testWidgets('$name: a clear error', (_) async {
        await expectLater(
          detector.detect(bytes()),
          throwsWith('could not be decoded'),
        );
      });
    }

    const badSizes = [
      (1, 1),
      (1, 500),
      (500, 1),
      (1, 2000),
      (2000, 1),
      (2, 801),
    ];
    for (final (width, height) in badSizes) {
      testWidgets('$width x $height: a clear error', (_) async {
        await expectLater(
          detector.detect(encoded('.png', width, height)),
          throwsWith('too small or too thin'),
        );
        final mat = blank(width, height);
        addTearDown(mat.dispose);
        await expectLater(detectMat(mat), throwsWith('too small or too thin'));
        await expectLater(
          detectFrame(width, height),
          throwsWith('too small or too thin'),
        );
      });
    }

    testWidgets('an empty Mat: a clear error', (_) async {
      final mat = cv.Mat.empty();
      addTearDown(mat.dispose);
      await expectLater(detectMat(mat), throwsWith('too small or too thin'));
    });

    testWidgets('a 0 x 0 camera frame: a clear error', (_) async {
      await expectLater(detectFrame(0, 0), throwsWith('too small or too thin'));
    });

    // A size that is fine by itself, but scaled down a side has 0 pixels left.
    for (final (width, height, maxDim) in const [
      (2, 800, 320),
      (800, 2, 320),
      (640, 480, 1),
      (640, 480, 0),
    ]) {
      testWidgets('a $width x $height camera frame scaled to $maxDim: a clear '
          'error', (_) async {
        await expectLater(
          detectFrame(width, height, maxDim: maxDim),
          throwsWith('scaled down to a longest side of $maxDim'),
        );
      });
    }

    for (final (width, height) in const [(2, 2), (2, 800), (800, 2)]) {
      testWidgets('$width x $height: the smallest that works', (_) async {
        await expectLater(
          detector.detect(encoded('.png', width, height)),
          completes,
        );
        final mat = blank(width, height);
        addTearDown(mat.dispose);
        await expectLater(detectMat(mat), completes);
        await expectLater(detectFrame(width, height, maxDim: 800), completes);
      });
    }

    testWidgets('the detector still works after all of these', (_) async {
      expect(await detector.detect(photo), isNotEmpty);
    });
  });
}
