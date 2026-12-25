// Model loading on a device: every CatModels mode, every error reason an
// app can meet, host fallback, and detection equivalence across modes. The
// files include animal_detection's body models, which CatModels covers too.
//
// The example app must first bundle its models with
// `dart run cat_detection:download_models` (no flags: --auto, which scans
// lib/ and finds every file the app uses). It writes the cat files to
// `assets/cat_detection/models/` and the animal_detection files to
// `assets/animal_detection/models/`, the folder animal_detection itself
// uses (so an app with both packages bundles them once), and lists both
// folders under `flutter: assets:`. CI does both.
//
//   flutter test integration_test/model_loading_integration_test.dart -d macos
//
// The web side of the same checks (the example app is FFI-only) lives in
// test_harness/model_loading_web.

// sha256Hex is the package's own SHA-256, not part of its public API.
// ignore_for_file: implementation_imports

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_litert/model_loading.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:cat_detection/cat_detection.dart';
import 'package:animal_detection/animal_detection.dart'
    as animal
    show AnimalModels, ModelFetcher, ModelFetchResponse;
import 'package:path_provider/path_provider.dart';

/// A model file the standard detection loads: animal_detection's body
/// detector, through CatModels. GitHub only.
const String testFile = 'superanimal_ssdlite_float16.tflite';

/// A second model file the standard detection loads: this package's face
/// localizer, also on Hugging Face.
const String otherFile = 'cat_face_localizer.tflite';

/// The pose model the standard detection loads.
const String poseFile = 'superanimal_rtmpose_s_float16.tflite';

/// An animal_detection file the standard detection loads, also on
/// animal_detection's Hugging Face repository.
const String classifierFile = 'species_classifier_float16.tflite';

/// A file the standard detection does not load.
const String unusedFile = 'superanimal_hrnet_w32_float16.tflite';

/// The asset folder of this package's own files.
const String catFolder = 'assets/cat_detection/models';

/// The asset folder of the animal_detection files: animal_detection's own.
const String animalFolder = 'assets/animal_detection/models';

/// The folder download_models puts [name] in, and CatModels.bundled() reads
/// it from first.
String folderOf(String name) =>
    CatModels.files.firstWhere((f) => f.name == name).package == 'cat_detection'
    ? catFolder
    : animalFolder;

/// The models the standard detection loads; mode B bundles exactly these.
final Set<String> detectionModels = CatDetector.modelFilesFor().toSet();

/// A host nothing listens on (connection refused at once).
const String unreachableHost = 'http://127.0.0.1:9/models';

/// A real host that answers 404 for every model file.
const String missingFolderHost =
    'https://raw.githubusercontent.com/hugocornellier/cat_detection/'
    'models-v1/no-such-folder';

/// The Hugging Face default host of this package.
final String huggingFaceHost = CatModels.defaultHosts.firstWhere(
  (host) => host.contains('huggingface.co'),
);

const String _sampleImage = 'integration_test/test_images/cat.jpg';
const Duration _noHang = Duration(minutes: 3);

/// Runs the standard detection (full mode: face localizer, face landmarks,
/// body detector, species classifier and RTMPose on `cat.jpg`, on the CPU)
/// with [models] (null: the default, [CatModels.bundled]).
Future<List<Cat>> runDetection(CatModels? models) async {
  final detector = CatDetector(
    mode: CatDetectionMode.full,
    poseModel: AnimalPoseModel.rtmpose,
    performanceConfig: PerformanceConfig.disabled,
  );
  await detector.initialize(models: models);
  try {
    final data = await rootBundle.load(_sampleImage);
    return await detector.detect(data.buffer.asUint8List());
  } finally {
    await detector.dispose();
  }
}

/// Fails unless [actual] and [expected] are the same detection result.
///
/// The same model bytes on the same backend give the same result, so the
/// tolerances only absorb float rounding: 0.5 px for boxes and keypoints,
/// 1e-3 for scores.
void expectEquivalent(List<Cat> actual, List<Cat>? expected, String mode) {
  expect(expected, isNotNull, reason: '$mode: no mode A result');
  final e = expected!;
  expect(actual.length, e.length, reason: '$mode: detection count');
  for (var i = 0; i < actual.length; i++) {
    final why = '$mode: cat $i';
    final a = actual[i];
    expect(a.species, e[i].species, reason: '$why species');
    expect(a.breed, e[i].breed, reason: '$why breed');
    expect(a.score, closeTo(e[i].score, 1e-3), reason: '$why score');
    final ab = a.boundingBox;
    final eb = e[i].boundingBox;
    expect(ab.left, closeTo(eb.left, 0.5), reason: '$why left');
    expect(ab.top, closeTo(eb.top, 0.5), reason: '$why top');
    expect(ab.right, closeTo(eb.right, 0.5), reason: '$why right');
    expect(ab.bottom, closeTo(eb.bottom, 0.5), reason: '$why bottom');
    final ap = a.pose?.landmarks ?? const [];
    final ep = e[i].pose?.landmarks ?? const [];
    expect(ap.length, ep.length, reason: '$why keypoint count');
    for (var k = 0; k < ap.length; k++) {
      expect(ap[k].x, closeTo(ep[k].x, 0.5), reason: '$why keypoint $k x');
      expect(ap[k].y, closeTo(ep[k].y, 0.5), reason: '$why keypoint $k y');
    }
    final af = a.face?.landmarks ?? const [];
    final ef = e[i].face?.landmarks ?? const [];
    expect(af.length, ef.length, reason: '$why face landmark count');
    for (var k = 0; k < af.length; k++) {
      expect(af[k].x, closeTo(ef[k].x, 0.5), reason: '$why face landmark $k x');
      expect(af[k].y, closeTo(ef[k].y, 0.5), reason: '$why face landmark $k y');
    }
  }
}

/// The expectations cat_detector_integration_test.dart holds for
/// `cat.jpg`: at least one cat with a valid box, and one with the 48 face
/// landmarks and the 24 SuperAnimal body keypoints.
void expectBaseline(List<Cat> cats) {
  expect(cats, isNotEmpty, reason: 'cat.jpg: at least one cat');
  for (final cat in cats) {
    final box = cat.boundingBox;
    expect(box.right, greaterThan(box.left));
    expect(box.bottom, greaterThan(box.top));
  }
  expect(
    cats.any((c) => c.face?.landmarks.length == numCatLandmarks),
    isTrue,
    reason: 'cat.jpg: face landmarks',
  );
  expect(
    cats.any((c) => c.pose?.landmarks.length == 24),
    isTrue,
    reason: 'cat.jpg: body keypoints',
  );
}

/// The published size of [name].
int sizeOf(String name) =>
    CatModels.files.firstWhere((f) => f.name == name).sizeBytes;

/// Fails unless [bytes] are exactly the published [name].
void expectVerified(String name, Uint8List bytes) {
  final entry = CatModels.files.firstWhere((f) => f.name == name);
  expect(bytes.length, entry.sizeBytes, reason: name);
  expect(sha256Hex(bytes), entry.sha256, reason: name);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  List<Cat>? bundledResult;

  // CatModels.clearCache() removes only the cat files: the animal_detection
  // files it downloads are animal_detection's, cleared by AnimalModels.
  Future<void> clearDownloads() async {
    await CatModels.download().clearCache();
    await animal.AnimalModels.download().clearCache();
  }

  group('A: models bundled by download_models --auto', () {
    test('every file the app uses is bundled and verified', () async {
      final models = CatModels.bundled();
      final names = CatModels.files.map((f) => f.name).toList();
      // The example uses every mode and both pose models, so --auto bundles
      // all six: the two cat face models and the four animal_detection ones.
      expect(names, hasLength(6));
      expect(await models.missing(names), isEmpty);
      for (final name in names) {
        expectVerified(name, await models.load(name).timeout(_noHang));
      }
    });

    test(
      'the animal files are bundled once, in animal_detection\'s folder',
      () async {
        final assets = (await AssetManifest.loadFromAssetBundle(
          rootBundle,
        )).listAssets();
        final animalFiles = CatModels.files
            .where((f) => f.package == 'animal_detection')
            .map((f) => f.name)
            .toList();
        expect(animalFiles, hasLength(4));
        for (final file in CatModels.files) {
          final name = file.name;
          final shared = animalFiles.contains(name);
          expect(file.bundledDirectory, shared ? animalFolder : null);
          expect(assets, contains('${folderOf(name)}/$name'), reason: name);
          expect(
            assets.where((a) => a.endsWith('/$name')),
            hasLength(1),
            reason: '$name is bundled once',
          );
          final data = await rootBundle.load('${folderOf(name)}/$name');
          expectVerified(
            name,
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          );
        }
        // animal_detection's own provider reads the same copies.
        final owner = animal.AnimalModels.bundled();
        for (final name in animalFiles) {
          expectVerified(name, await owner.load(name).timeout(_noHang));
        }
      },
    );

    // The first detection of the run. On a slow Windows runner it can pass the
    // default 30 s test timeout, which would fire before _noHang.
    test('detection works with the bundled models', () async {
      bundledResult = await runDetection(CatModels.bundled()).timeout(_noHang);
      expectBaseline(bundledResult!);
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('the default (no models argument) is the bundled mode', () async {
      final result = await runDetection(null).timeout(_noHang);
      expectEquivalent(result, bundledResult, 'default');
    });
  });

  group('B: only the chosen models bundled (--models)', () {
    test('detection works with only its own models bundled', () async {
      final bundle = _SubsetBundle(detectionModels);
      final result = await runDetection(
        CatModels.bundled(bundle: bundle),
      ).timeout(_noHang);
      expectEquivalent(result, bundledResult, 'B');
      expect(bundle.served.toSet(), detectionModels);
    });

    test('an unbundled model fails with notBundled and the fix', () async {
      final models = CatModels.bundled(bundle: _SubsetBundle(detectionModels));
      expect(await models.missing([unusedFile, testFile]), [unusedFile]);
      final error = await _failure(models.load(unusedFile));
      expect(error.reason, ModelErrorReason.notBundled);
      expect(error.file, unusedFile);
      expect(
        error.message,
        contains('dart run cat_detection:download_models --models '),
      );
      // An animal_detection file: bundled in animal_detection's folder.
      expect(error.message, contains('- $animalFolder/\n'));
      expect(error.message, contains('shared with that package'));
      expect(error.attempts.map((a) => a.detail), [
        '$animalFolder/$unusedFile is not in the app bundle.',
        '$catFolder/$unusedFile is not in the app bundle.',
      ]);
      final own = await _failure(
        CatModels.bundled(bundle: _SubsetBundle({})).load(otherFile),
      );
      expect(own.reason, ModelErrorReason.notBundled);
      expect(own.message, contains('- $catFolder/\n'));
      expect(own.message, isNot(contains(animalFolder)));
    });

    test('an animal file in the cat folder is the fallback', () async {
      // As an app bundled before the animal files moved to their owner's
      // folder: they are only in assets/cat_detection/models/.
      final bundle = _OldLayoutBundle();
      final models = CatModels.bundled(bundle: bundle);
      expectVerified(testFile, await models.load(testFile).timeout(_noHang));
      expect(bundle.served, ['$catFolder/$testFile']);
      final result = await runDetection(models).timeout(_noHang);
      expectEquivalent(result, bundledResult, 'fallback');
    });

    test('an explicit directory is the only folder', () async {
      final models = CatModels.bundled(directory: animalFolder);
      expectVerified(testFile, await models.load(testFile).timeout(_noHang));
      expect(await models.isAvailable(otherFile), isFalse);
      final error = await _failure(models.load(otherFile));
      expect(error.reason, ModelErrorReason.notBundled);
      expect(error.message, contains('--out $animalFolder'));
    });

    test('the real asset bundle reports a missing folder clearly', () async {
      final models = CatModels.bundled(
        directory: 'assets/cat_detection/not_bundled',
      );
      expect(await models.isAvailable(testFile), isFalse);
      final error = await _failure(models.load(testFile));
      expect(error.reason, ModelErrorReason.notBundled);
      expect(error.message, contains('--out assets/cat_detection/not_bundled'));
    });
  });

  group('C: models downloaded at runtime', () {
    setUp(clearDownloads);
    tearDown(clearDownloads);

    test('download with progress, cache, remove and clearCache', () async {
      final fetcher = _CountingFetcher();
      final models = CatModels.download(fetcher: fetcher);
      final names = [testFile, otherFile];
      expect(await models.missing(names), names);

      final events = <ModelDownloadProgress>[];
      await models.download(names, onProgress: events.add).timeout(_noHang);
      expect(events, isNotEmpty);
      expect(events.last.fraction, 1.0);
      // The body is streamed: progress moves while each file arrives.
      for (final name in names) {
        final partial = events.where(
          (e) => e.file == name && e.fileBytes < e.fileTotal,
        );
        expect(partial.length, greaterThan(1), reason: '$name progress');
      }
      expect(events.last.bytes, events.last.totalBytes);
      for (var i = 1; i < events.length; i++) {
        expect(
          events[i].fraction,
          greaterThanOrEqualTo(events[i - 1].fraction),
          reason: 'progress never goes back',
        );
      }
      expect(events.map((e) => e.file).toSet(), names.toSet());
      expect(await models.missing(names), isEmpty);
      // Each file is stored in its owner's folder of the default app folder:
      // the animal_detection file where animal_detection keeps it.
      final sep = Platform.pathSeparator;
      final catDir = (await models.debugCacheDirectory(otherFile))!;
      final animalDir = (await models.debugCacheDirectory(testFile))!;
      expect(catDir, endsWith('${sep}cat_detection${sep}models-v1'));
      expect(animalDir, endsWith('${sep}animal_detection${sep}models-v1'));
      expect(
        await animal.AnimalModels.download().debugCacheDirectory(testFile),
        animalDir,
      );
      expect(File('$catDir$sep$otherFile').lengthSync(), sizeOf(otherFile));
      expect(File('$animalDir$sep$testFile').lengthSync(), sizeOf(testFile));
      final requests = fetcher.requests;
      expect(requests, 2);

      // Served from the cache: a fetcher that throws is never used.
      final offline = CatModels.download(fetcher: _ThrowingFetcher());
      expectVerified(testFile, await offline.load(testFile));
      expectVerified(otherFile, await offline.load(otherFile));

      // Nothing left to download: one final event at 1.0, no request.
      final again = <ModelDownloadProgress>[];
      await models.download(names, onProgress: again.add);
      expect(again.single.fraction, 1.0);
      expect(fetcher.requests, requests);

      await models.remove(testFile);
      expect(await models.isAvailable(testFile), isFalse);
      expect(await models.isAvailable(otherFile), isTrue);
      expect(File('$animalDir$sep$testFile').existsSync(), isFalse);

      // clearCache removes the cat files and partial downloads of them, and
      // nothing else: not an app file, not animal_detection's files.
      expectVerified(classifierFile, await models.load(classifierFile));
      final foreign = File('$catDir${sep}app_file.txt')
        ..writeAsStringSync('kept');
      final part = File('$catDir$sep$otherFile.4242.9f3a.part')
        ..writeAsBytesSync([0]);
      await models.clearCache();
      expect(await models.isAvailable(otherFile), isFalse);
      expect(File('$catDir$sep$otherFile').existsSync(), isFalse);
      expect(part.existsSync(), isFalse, reason: 'partial download removed');
      expect(foreign.readAsStringSync(), 'kept', reason: 'other file kept');
      foreign.deleteSync();
      expect(
        await models.isAvailable(classifierFile),
        isTrue,
        reason: 'an animal_detection file is animal_detection\'s to clear',
      );
      expect(
        File('$animalDir$sep$classifierFile').lengthSync(),
        sizeOf(classifierFile),
      );
    });

    test('clearCache keeps the app files of a cacheDirectory folder', () async {
      // An app folder passed as is, with the app's own files in it.
      final appFolder = await Directory.systemTemp.createTemp('app_folder_');
      addTearDown(() => appFolder.delete(recursive: true));
      String inFolder(String name) =>
          '${appFolder.path}${Platform.pathSeparator}$name';
      File(inFolder('notes.txt')).writeAsStringSync('the app own file');
      Directory(inFolder('photos')).createSync();
      File(
        '${inFolder('photos')}${Platform.pathSeparator}$otherFile',
      ).writeAsBytesSync([7]);

      final fetcher = _CountingFetcher();
      final models = CatModels.download(
        cacheDirectory: appFolder.path,
        fetcher: fetcher,
      );
      expect(await models.debugCacheDirectory(otherFile), appFolder.path);
      await models.download([otherFile]).timeout(_noHang);
      expect(File(inFolder(otherFile)).existsSync(), isTrue);
      await models.clearCache();
      expect(await models.isAvailable(otherFile), isFalse);
      expect(File(inFolder(otherFile)).existsSync(), isFalse);
      expect(
        File(inFolder('notes.txt')).readAsStringSync(),
        'the app own file',
      );
      expect(
        File(
          '${inFolder('photos')}${Platform.pathSeparator}$otherFile',
        ).readAsBytesSync(),
        [7],
      );
      // Downloads work again after clearCache.
      expectVerified(otherFile, await models.load(otherFile).timeout(_noHang));
      expect(fetcher.requests, 2);
    });

    test('concurrent loads of one file share one download', () async {
      final fetcher = _CountingFetcher();
      final models = CatModels.download(fetcher: fetcher);
      final results = await Future.wait([
        models.load(testFile),
        models.load(testFile),
        models.load(testFile),
      ]).timeout(_noHang);
      expect(fetcher.requests, 1);
      for (final bytes in results) {
        expectVerified(testFile, bytes);
      }
    });

    test('the download cache is shared with animal_detection', () async {
      final fetcher = _CountingFetcher();
      final models = CatModels.download(fetcher: fetcher);
      expectVerified(
        classifierFile,
        await models.load(classifierFile).timeout(_noHang),
      );
      expect(fetcher.requests, 1);
      // animal_detection's own provider finds the copy CatModels cached.
      final owner = animal.AnimalModels.download(
        fetcher: _AnimalThrowingFetcher(),
      );
      expect(await owner.isAvailable(classifierFile), isTrue);
      expectVerified(classifierFile, await owner.load(classifierFile));
      await owner.remove(classifierFile);
      expect(await models.isAvailable(classifierFile), isFalse);
    });

    test('detection works with downloads into a fresh cache', () async {
      final result = await runDetection(CatModels.download()).timeout(_noHang);
      expectEquivalent(result, bundledResult, 'C');
    });
  });

  group('D: bundled, downloaded and excluded together', () {
    setUp(clearDownloads);
    tearDown(clearDownloads);

    test('one bundled, one downloaded, one excluded (notAllowed)', () async {
      final fetcher = _CountingFetcher();
      final models = CatModels.bundledThenDownload(
        bundle: _SubsetBundle({testFile}),
        allowedModels: {otherFile},
        fetcher: fetcher,
      );

      expectVerified(testFile, await models.load(testFile));
      expect(fetcher.requests, 0, reason: 'bundled: no download');

      expectVerified(otherFile, await models.load(otherFile).timeout(_noHang));
      expect(fetcher.requests, 1, reason: 'downloaded');

      final error = await _failure(models.load(poseFile));
      expect(error.reason, ModelErrorReason.notAllowed);
      expect(error.file, poseFile);
      expect(error.message, contains('excluded'));
      expect(fetcher.requests, 1, reason: 'excluded: no network');

      // The detector needs excluded models, so it fails the same way.
      final detection = await _failure(runDetection(models));
      expect(detection.reason, ModelErrorReason.notAllowed);
      expect(fetcher.requests, 1, reason: 'excluded: still no network');
    });
  });

  group('custom loader', () {
    test('detection uses exactly the bytes the app supplies', () async {
      final requested = <String>[];
      final bundled = CatModels.bundled();
      final models = CatModels.custom((name) {
        requested.add(name);
        return bundled.load(name);
      });
      final result = await runDetection(models).timeout(_noHang);
      expectEquivalent(result, bundledResult, 'custom');
      expect(requested.toSet(), detectionModels);
    });

    test('a failing custom loader surfaces its own error', () async {
      final models = CatModels.custom(
        (name) => Future.error(StateError('custom loader failed for $name')),
      );
      await expectLater(
        runDetection(models).timeout(_noHang),
        throwsA(predicate((Object e) => '$e'.contains('custom loader failed'))),
      );
    });
  });

  group('app folder', () {
    test('the default cache folder of this platform', () async {
      final sep = Platform.pathSeparator;
      final tail = '${sep}cat_detection${sep}models-v1';
      final support = (await getApplicationSupportDirectory()).path;
      // Printed first, so a failing folder lookup still shows the inputs.
      // ignore: avoid_print
      print(
        'APP FOLDER ${Platform.operatingSystem} inputs: '
        'path_provider=$support systemTemp=${Directory.systemTemp.path} '
        'exe=${Platform.resolvedExecutable} '
        'environment=${Platform.environment.length} variables',
      );
      final folder = await CatModels.download().debugCacheDirectory(otherFile);
      final again = await CatModels.bundledThenDownload().debugCacheDirectory(
        otherFile,
      );
      final animalFolder = await CatModels.download().debugCacheDirectory(
        testFile,
      );
      // ignore: avoid_print
      print(
        'APP FOLDER ${Platform.operatingSystem}: core=$folder '
        'path_provider=$support systemTemp=${Directory.systemTemp.path} '
        'exe=${Platform.resolvedExecutable}',
      );
      expect(folder, isNotNull);
      expect(again, folder, reason: 'the same in two providers');
      expect(await CatModels.bundled().debugCacheDirectory(otherFile), isNull);
      final env = Platform.environment;
      final String expected;
      if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
        // On macOS this is ~/Library/Application Support/<bundle id>, the
        // id read from the app's Info.plist.
        expected = support;
      } else if (Platform.isWindows) {
        expected = '${env['LOCALAPPDATA']}\\cat_detection_example';
      } else {
        final xdg = env['XDG_DATA_HOME'];
        final base = xdg != null && xdg.startsWith('/')
            ? xdg
            : '${env['HOME']}/.local/share';
        expected = '$base/cat_detection_example';
      }
      expect(folder, '$expected$tail');
      // The animal_detection files: animal_detection's folder in the same
      // app folder, the one AnimalModels uses.
      expect(animalFolder, '$expected${sep}animal_detection${sep}models-v1');
      expect(
        await animal.AnimalModels.download().debugCacheDirectory(testFile),
        animalFolder,
      );
      if (Platform.isMacOS) {
        expect(support, endsWith('/com.example.catDetectionExample'));
      }

      // Writable: the cache can create the folder and a file in it.
      await Directory(folder!).create(recursive: true);
      final probe = File('$folder${sep}write_probe.txt');
      await probe.writeAsString('ok', flush: true);
      expect(await probe.readAsString(), 'ok');
      await probe.delete();
    });
  });

  group('errors and host fallback', () {
    setUp(clearDownloads);
    tearDown(clearDownloads);

    test('wrong bytes from a custom host fail with checksumMismatch', () async {
      final models = CatModels.download(
        hosts: const ['https://models.example.com/cat'],
        attemptsPerHost: 2,
        fetcher: _WrongBytesFetcher(),
      );
      final error = await _failure(models.load(testFile));
      expect(error.reason, ModelErrorReason.checksumMismatch);
      expect(error.file, testFile);
      expect(error.attempts, hasLength(2));
      expect(
        error.attempts.map((a) => a.reason),
        everyElement(ModelErrorReason.checksumMismatch),
      );
      expect(error.message, contains('models.example.com'));
      expect(await models.isAvailable(testFile), isFalse, reason: 'not cached');
    });

    test('an unreachable first host falls back to Hugging Face', () async {
      final fetcher = _CountingFetcher();
      final models = CatModels.download(
        hosts: [unreachableHost, huggingFaceHost],
        attemptsPerHost: 1,
        fetcher: fetcher,
      );
      expectVerified(otherFile, await models.load(otherFile).timeout(_noHang));
      expect(fetcher.urls, hasLength(2));
      expect(fetcher.urls.first.host, '127.0.0.1');
      expect(fetcher.urls.last.host, 'huggingface.co');
    });

    test('a 404 on the first host falls back to Hugging Face', () async {
      final fetcher = _CountingFetcher();
      final models = CatModels.download(
        hosts: [missingFolderHost, huggingFaceHost],
        fetcher: fetcher,
      );
      expectVerified(otherFile, await models.load(otherFile).timeout(_noHang));
      // A 404 is not retried: one request per host.
      expect(fetcher.urls, hasLength(2));
      expect(fetcher.urls.first.host, 'raw.githubusercontent.com');
      expect(fetcher.urls.last.host, 'huggingface.co');
    });

    test('an animal_detection file resolves to its own package host', () async {
      // The cat Hugging Face base stands for "Hugging Face": an included
      // animal_detection file is fetched from animal_detection's repository.
      final fetcher = _CountingFetcher();
      final models = CatModels.download(
        hosts: [unreachableHost, huggingFaceHost],
        attemptsPerHost: 1,
        fetcher: fetcher,
      );
      expectVerified(
        classifierFile,
        await models.load(classifierFile).timeout(_noHang),
      );
      expect(fetcher.urls, hasLength(2));
      expect(fetcher.urls.last.host, 'huggingface.co');
      expect(fetcher.urls.last.path, contains('animal_detection-models'));
    });

    test('a file no configured host carries fails with notFound', () async {
      // The SuperAnimal files are on GitHub only.
      final models = CatModels.download(hosts: [huggingFaceHost]);
      final error = await _failure(models.load(testFile));
      expect(error.reason, ModelErrorReason.notFound);
      expect(error.file, testFile);
    });
  });
}

/// The [CatModelException] [future] fails with, without hanging.
Future<CatModelException> _failure(Future<Object?> future) async {
  final Object? error = await future
      .timeout(_noHang)
      .then<Object?>((_) => null, onError: (Object e) => e);
  expect(error, isA<CatModelException>());
  return error! as CatModelException;
}

/// The app's real asset bundle, limited to [models], each in its default
/// asset folder: other model files behave as if they were not bundled. It
/// has no asset manifest, so the provider checks each file by loading it.
class _SubsetBundle extends CachingAssetBundle {
  _SubsetBundle(this.models);

  final Set<String> models;
  final List<String> served = [];

  @override
  Future<ByteData> load(String key) async {
    final name = key.split('/').last;
    if (models.contains(name) && key == '${folderOf(name)}/$name') {
      served.add(name);
      return rootBundle.load(key);
    }
    throw FlutterError('Unable to load asset: "$key".');
  }
}

/// The app's real asset bundle with every model file in
/// assets/cat_detection/models/ (the layout before the animal files moved
/// to their owner's folder) and nothing in assets/animal_detection/models/.
class _OldLayoutBundle extends CachingAssetBundle {
  final List<String> served = [];

  @override
  Future<ByteData> load(String key) async {
    if (key.startsWith('$catFolder/')) {
      final name = key.substring(catFolder.length + 1);
      served.add(key);
      return rootBundle.load('${folderOf(name)}/$name');
    }
    throw FlutterError('Unable to load asset: "$key".');
  }
}

/// The built-in fetcher, recording the URL of each download.
///
/// The loader asks a host again after a failure that may go away (a network
/// error, a timeout, HTTP 408, 429 or 5xx), and the real hosts have those now
/// and then. Such a retry is still the same download, so it is not recorded
/// again. Any other repeated request is, a second one after a 404 included.
class _CountingFetcher extends ModelFetcher {
  final ModelFetcher _inner = ModelFetcher.platform();
  final List<Uri> urls = [];
  final Set<Uri> _mayRetry = {};

  int get requests => urls.length;

  @override
  Future<ModelFetchResponse> get(Uri uri) async {
    if (!_mayRetry.remove(uri)) urls.add(uri);
    final ModelFetchResponse response;
    try {
      response = await _inner.get(uri);
    } catch (_) {
      _mayRetry.add(uri);
      rethrow;
    }
    final status = response.statusCode;
    if (status == 408 || status == 429 || status >= 500) _mayRetry.add(uri);
    return ModelFetchResponse(
      statusCode: status,
      contentLength: response.contentLength,
      body: response.body.handleError((Object error, StackTrace stack) {
        _mayRetry.add(uri);
        Error.throwWithStackTrace(error, stack);
      }),
    );
  }
}

/// A fetcher that fails every request, to prove a load used no network.
class _ThrowingFetcher extends ModelFetcher {
  @override
  Future<ModelFetchResponse> get(Uri uri) =>
      throw StateError('network used for $uri');
}

/// A fetcher that answers every request with 1000 wrong bytes.
class _WrongBytesFetcher extends ModelFetcher {
  @override
  Future<ModelFetchResponse> get(Uri uri) async => ModelFetchResponse(
    statusCode: 200,
    contentLength: 1000,
    body: Stream.value(List.filled(1000, 7)),
  );
}

/// [_ThrowingFetcher] for animal_detection's provider: each package has its
/// own copy of the model loading core, so its own ModelFetcher type.
class _AnimalThrowingFetcher extends animal.ModelFetcher {
  @override
  Future<animal.ModelFetchResponse> get(Uri uri) =>
      throw StateError('network used for $uri');
}
