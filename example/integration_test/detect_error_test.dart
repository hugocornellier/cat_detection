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
    // Bytes that are no image still mean "no cats".
    expect(await core.detect(Uint8List.fromList([0, 1, 2, 3])), isEmpty);
  });
}
