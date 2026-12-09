// The usage map that `download_models --auto` reads must pick the files each
// detector configuration loads (CatDetector.modelFilesFor).
//
// The map can gate a file on an enum value only through that enum's own
// option, so the pose model files sit under `poseModel` and the face and body
// files under `mode`. Two combinations therefore bundle one file more than
// they load: a body mode with HRNet also bundles RTMPose (listed in the mode),
// and faceOnly with HRNet also bundles HRNet (listed in the pose model). Every
// other combination is exact, and none ever misses a file.
//
// It imports the detector's file lists, which pull in FFI, so it runs on the
// VM only.
@TestOn('vm')
library;

import 'package:cat_detection/src/cat_model_files.dart';
import 'package:cat_detection/src/model_loading/cat_detection_model_manifest.dart';
import 'package:cat_detection/src/model_loading/core/model_usage_scanner.dart';
import 'package:cat_detection/src/types.dart';
import 'package:flutter_test/flutter_test.dart';

const String _rtmpose = 'superanimal_rtmpose_s_float16.tflite';
const String _hrnet = 'superanimal_hrnet_w32_float16.tflite';

List<String> _sorted(Iterable<String> files) => files.toList()..sort();

List<String> _scan(String source) {
  final scan = scanModelUsage(catDetectionModelManifest, {
    'lib/main.dart': source,
  });
  expect(scan.used, isTrue, reason: source);
  return _sorted(scan.files);
}

/// The files the map picks for [mode] and [pose]: exactly the loaded files,
/// plus the one extra file of the two combinations the header describes.
List<String> _expected(CatDetectionMode mode, AnimalPoseModel pose) {
  final files = catModelFilesFor(mode: mode, poseModel: pose).toSet();
  if (pose == AnimalPoseModel.hrnet) {
    if (catModeNeedsBody(mode)) files.add(_rtmpose);
    if (!catModeNeedsBody(mode)) files.add(_hrnet);
  }
  return _sorted(files);
}

void main() {
  for (final mode in CatDetectionMode.values) {
    for (final pose in AnimalPoseModel.values) {
      final source =
          'final d = CatDetector(mode: CatDetectionMode.${mode.name}, '
          'poseModel: AnimalPoseModel.${pose.name});';
      test(source, () {
        final picked = _scan(source);
        expect(picked, _expected(mode, pose));
        expect(
          picked,
          containsAll(catModelFilesFor(mode: mode, poseModel: pose)),
          reason: 'never misses a file',
        );
      });
    }
  }

  test('CatDetector() with the defaults', () {
    expect(_scan('final d = CatDetector();'), _sorted(catModelFilesFor()));
  });

  test('CatDetector.create() with the defaults', () {
    expect(
      _scan('final d = await CatDetector.create();'),
      _sorted(catModelFilesFor()),
    );
  });

  test('the enum shorthand is read as a constant', () {
    expect(
      _scan('final d = CatDetector(mode: .faceOnly);'),
      _sorted(catModelFilesFor(mode: CatDetectionMode.faceOnly)),
    );
  });

  test('a non-constant choice takes every file it could need', () {
    final scan = scanModelUsage(catDetectionModelManifest, {
      'lib/main.dart': 'final d = CatDetector(mode: chosen, poseModel: p);',
    });
    expect(
      _sorted(scan.files),
      _sorted(catDetectionModelManifest.files.map((f) => f.name)),
    );
    expect(scan.reasons.join('\n'), contains('is not a constant'));
  });

  test('every model file of the manifest is reachable from the map', () {
    final all = _sorted({
      for (final mode in CatDetectionMode.values)
        for (final pose in AnimalPoseModel.values)
          ...catModelFilesFor(mode: mode, poseModel: pose),
    });
    expect(_sorted(catDetectionModelManifest.files.map((f) => f.name)), all);
  });
}
