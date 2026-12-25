// Model loading in a real browser: the web side of
// example/integration_test/model_loading_integration_test.dart (the example
// app is FFI-only, so detection itself cannot run here). Every mode, every
// error reason an app can meet, host fallback, and CORS on the default web
// hosts (raw.githubusercontent.com and Hugging Face).
//
// First bundle one file (mode B, `--models`):
//   dart run cat_detection:download_models --models superanimal_ssdlite_float16.tflite
// (an animal_detection file, so it goes to assets/animal_detection/models/,
// the folder animal_detection itself uses), then run it with chromedriver on port 4444:
//   flutter drive --profile --driver=test_driver/integration_test.dart \
//     --target=integration_test/model_loading_web_test.dart \
//     -d web-server --browser-name=chrome

// The harness tests the package's model-loading library on its own; the
// public cat_detection.dart library needs FFI.
//
// The bundled file is one of animal_detection's (CatModels covers the
// animal_detection files the body modes run), so the include path is checked
// in the browser too.
// ignore_for_file: implementation_imports

import 'dart:async';
import 'dart:js_interop';

import 'package:animal_detection/src/model_loading/animal_detection_model_loading.dart'
    as animal
    show AnimalModels, ModelFetcher, ModelFetchResponse;
import 'package:cat_detection/src/model_loading/cat_detection_model_loading.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_litert/model_loading.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web/web.dart' as web;

import 'web_test_reporting.dart';

/// The one file the harness bundles: an animal_detection file (GitHub only).
const String bundledFile = 'superanimal_ssdlite_float16.tflite';

/// A file it downloads: this package's face localizer (on GitHub and Hugging
/// Face).
const String downloadFile = 'cat_face_localizer.tflite';

/// A second file it downloads (on GitHub and Hugging Face).
const String secondFile = 'cat_face_landmarks_full.tflite';

/// An animal_detection file on animal_detection's Hugging Face repository.
const String classifierFile = 'species_classifier_float16.tflite';

/// A file it never allows.
const String excludedFile = 'superanimal_rtmpose_s_float16.tflite';

/// A host nothing listens on (connection refused at once).
const String unreachableHost = 'http://127.0.0.1:9/models';

/// A real host that answers 404 (with CORS) for every model file.
const String missingFolderHost =
    'https://raw.githubusercontent.com/hugocornellier/cat_detection/'
    'models-v1/no-such-folder';

/// The Hugging Face default host of the package.
final String huggingFaceHost = CatModels.defaultHosts.firstWhere(
  (host) => host.contains('huggingface.co'),
);

/// The default hosts with Hugging Face first. The others are asked when it
/// does not answer.
final List<String> huggingFaceFirst = {
  huggingFaceHost,
  ...CatModels.defaultHosts,
}.toList();

const Duration _noHang = Duration(minutes: 3);

/// For the tests that download: the default of 30 seconds is too short when a
/// host is slow or has to be asked again.
const Timeout _networkTimeout = Timeout(Duration(minutes: 5));

/// Tries per host when the real hosts serve the files, with a minute of waits
/// in all: they can fail for longer than the default 3 tries last.
const int _attempts = 7;

/// The asset folder of this package's own files.
const String catFolder = 'assets/cat_detection/models';

/// The asset folder of the animal_detection files: animal_detection's own.
const String animalFolder = 'assets/animal_detection/models';

void expectVerified(String name, Uint8List bytes) {
  final entry = CatModels.files.firstWhere((f) => f.name == name);
  expect(bytes.length, entry.sizeBytes, reason: name);
  expect(sha256Hex(bytes), entry.sha256, reason: name);
}

void main() {
  reportTestsToDriver();

  // CatModels.clearCache() removes only the cat files: the animal_detection
  // files it downloads are animal_detection's, cleared by AnimalModels.
  Future<void> clearDownloads() async {
    await CatModels.download().clearCache();
    await animal.AnimalModels.download().clearCache();
  }

  test('runs in a browser', () {
    expect(kIsWeb, isTrue);
    // GitHub release downloads send no CORS headers, so the web hosts are
    // raw.githubusercontent.com and Hugging Face.
    expect(
      CatModels.defaultHosts.where((h) => h.contains('/releases/download/')),
      isEmpty,
    );
  });

  group('B: one file bundled with download_models --models', () {
    test('the bundled file loads and is verified', () async {
      final models = CatModels.bundled();
      expect(await models.missing([bundledFile, downloadFile]), [downloadFile]);
      expectVerified(bundledFile, await models.load(bundledFile));
    });

    test('it is bundled once, in animal_detection\'s folder', () async {
      final assets = (await AssetManifest.loadFromAssetBundle(
        rootBundle,
      )).listAssets();
      expect(assets.where((a) => a.endsWith('.tflite')), [
        '$animalFolder/$bundledFile',
      ]);
      expect(
        CatModels.files.firstWhere((f) => f.name == bundledFile).package,
        'animal_detection',
      );
      // animal_detection's own provider reads the same copy.
      expectVerified(
        bundledFile,
        await animal.AnimalModels.bundled().load(bundledFile),
      );
      // An explicit directory is the only folder.
      expectVerified(
        bundledFile,
        await CatModels.bundled(directory: animalFolder).load(bundledFile),
      );
      expect(
        await CatModels.bundled(directory: catFolder).isAvailable(bundledFile),
        isFalse,
      );
    });

    test('an animal file in the cat folder is the fallback', () async {
      final bundle = _OldLayoutBundle();
      final models = CatModels.bundled(bundle: bundle);
      expectVerified(bundledFile, await models.load(bundledFile));
      expect(bundle.served, ['$catFolder/$bundledFile']);
    });

    test('an unbundled file fails with notBundled and the fix', () async {
      final error = await _failure(CatModels.bundled().load(downloadFile));
      expect(error.reason, ModelErrorReason.notBundled);
      expect(error.file, downloadFile);
      expect(
        error.message,
        contains(
          'dart run cat_detection:download_models --models $downloadFile',
        ),
      );
      expect(error.message, contains('- $catFolder/\n'));
      final shared = await _failure(CatModels.bundled().load(classifierFile));
      expect(shared.reason, ModelErrorReason.notBundled);
      expect(shared.message, contains('- $animalFolder/\n'));
      expect(shared.message, contains('shared with that package'));
      expect(shared.attempts.map((a) => a.detail), [
        '$animalFolder/$classifierFile is not in the app bundle.',
        '$catFolder/$classifierFile is not in the app bundle.',
      ]);
    });

    test('a missing asset folder fails with notBundled', () async {
      final models = CatModels.bundled(
        directory: 'assets/cat_detection/not_bundled',
      );
      expect(await models.isAvailable(bundledFile), isFalse);
      final error = await _failure(models.load(bundledFile));
      expect(error.reason, ModelErrorReason.notBundled);
      expect(error.message, contains('--out assets/cat_detection/not_bundled'));
    });
  });

  group('C: downloaded at runtime from the default web hosts', () {
    setUp(clearDownloads);
    tearDown(clearDownloads);

    test('download with progress, cache, remove and clearCache', () async {
      final fetcher = _CountingFetcher();
      final models = CatModels.download(
        attemptsPerHost: _attempts,
        fetcher: fetcher,
      );
      final names = [secondFile, downloadFile];
      expect(await models.missing(names), names);

      final events = <ModelDownloadProgress>[];
      await models.download(names, onProgress: events.add).timeout(_noHang);
      expect(events.last.fraction, 1.0);
      expect(events.last.bytes, events.last.totalBytes);
      // fetch's body is read with a stream reader: progress moves while
      // each file arrives.
      for (final name in names) {
        final partial = events.where(
          (e) => e.file == name && e.fileBytes < e.fileTotal,
        );
        expect(partial.length, greaterThan(1), reason: '$name progress');
      }
      // The web cache is Cache Storage, not a folder.
      expect(await models.debugCacheDirectory(downloadFile), isNull);
      expect(
        _timesBack(events),
        lessThanOrEqualTo(fetcher.requests - names.length),
        reason: 'progress goes back only for a retry',
      );
      // The first default web host is raw.githubusercontent.com. Hugging
      // Face follows when that does not answer.
      expect(fetcher.hosts.first, 'raw.githubusercontent.com');
      expect(fetcher.notFound, isEmpty);
      expect(fetcher.downloads, unorderedEquals(names));
      expect(await models.missing(names), isEmpty);

      // Served from the browser cache: a fetcher that throws is never used.
      final offline = CatModels.download(fetcher: _ThrowingFetcher());
      expectVerified(secondFile, await offline.load(secondFile));
      expectVerified(downloadFile, await offline.load(downloadFile));

      await models.remove(secondFile);
      expect(await models.isAvailable(secondFile), isFalse);
      expect(await models.isAvailable(downloadFile), isTrue);
      // clearCache removes only the cat model entries: another entry in the
      // same Cache Storage cache stays, and so do animal_detection's files.
      expectVerified(
        classifierFile,
        await models.load(classifierFile).timeout(_noHang),
      );
      final version = CatModels.files.first.version;
      final cache = await web.window.caches
          .open('cat_detection-$version')
          .toDart;
      const foreignKey = 'https://model-cache.invalid/app_entry.txt';
      await cache.put(foreignKey.toJS, web.Response('kept'.toJS)).toDart;
      await models.clearCache();
      expect(await models.isAvailable(downloadFile), isFalse);
      expect(await cache.match(foreignKey.toJS).toDart, isNotNull);
      await cache.delete(foreignKey.toJS).toDart;
      expect(
        await models.isAvailable(classifierFile),
        isTrue,
        reason: 'an animal_detection file is animal_detection\'s to clear',
      );
    }, timeout: _networkTimeout);

    test('the browser cache is shared with animal_detection', () async {
      final fetcher = _CountingFetcher();
      final models = CatModels.download(
        attemptsPerHost: _attempts,
        fetcher: fetcher,
      );
      expectVerified(
        classifierFile,
        await models.load(classifierFile).timeout(_noHang),
      );
      expect(fetcher.downloads, [classifierFile]);
      final owner = animal.AnimalModels.download(
        fetcher: _AnimalThrowingFetcher(),
      );
      expect(await owner.isAvailable(classifierFile), isTrue);
      expectVerified(classifierFile, await owner.load(classifierFile));
      await owner.remove(classifierFile);
      expect(await models.isAvailable(classifierFile), isFalse);
    }, timeout: _networkTimeout);

    test('concurrent loads of one file share one download', () async {
      final fetcher = _CountingFetcher();
      final models = CatModels.download(
        attemptsPerHost: _attempts,
        fetcher: fetcher,
      );
      final results = await Future.wait([
        models.load(downloadFile),
        models.load(downloadFile),
      ]).timeout(_noHang);
      expect(fetcher.downloads, [downloadFile]);
      for (final bytes in results) {
        expectVerified(downloadFile, bytes);
      }
    }, timeout: _networkTimeout);
  });

  group('D: bundled, downloaded and excluded together', () {
    setUp(clearDownloads);
    tearDown(clearDownloads);

    test('one bundled, one downloaded, one excluded (notAllowed)', () async {
      final fetcher = _CountingFetcher();
      final models = CatModels.bundledThenDownload(
        attemptsPerHost: _attempts,
        allowedModels: {downloadFile},
        fetcher: fetcher,
      );
      expectVerified(bundledFile, await models.load(bundledFile));
      expect(fetcher.requests, 0, reason: 'bundled: no download');
      expectVerified(
        downloadFile,
        await models.load(downloadFile).timeout(_noHang),
      );
      expect(fetcher.downloads, [downloadFile], reason: 'downloaded');
      final requests = fetcher.requests;
      final error = await _failure(models.load(excludedFile));
      expect(error.reason, ModelErrorReason.notAllowed);
      expect(error.file, excludedFile);
      expect(fetcher.requests, requests, reason: 'excluded: no network');
    }, timeout: _networkTimeout);
  });

  test('custom loader: the bytes the app supplies', () async {
    final bundled = CatModels.bundled();
    final requested = <String>[];
    final models = CatModels.custom((name) {
      requested.add(name);
      return bundled.load(name);
    });
    expectVerified(bundledFile, await models.load(bundledFile));
    expect(requested, [bundledFile]);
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
      final error = await _failure(models.load(bundledFile));
      expect(error.reason, ModelErrorReason.checksumMismatch);
      expect(error.attempts, hasLength(2));
      expect(error.message, contains('models.example.com'));
    });

    test('Hugging Face alone serves its file (CORS)', () async {
      final fetcher = _CountingFetcher();
      final models = CatModels.download(
        attemptsPerHost: _attempts,
        hosts: [huggingFaceHost],
        fetcher: fetcher,
      );
      expectVerified(
        downloadFile,
        await models.load(downloadFile).timeout(_noHang),
      );
      expect(fetcher.hosts, ['huggingface.co']);
    }, timeout: _networkTimeout);

    test('an unreachable first host falls back to Hugging Face', () async {
      final fetcher = _CountingFetcher();
      final models = CatModels.download(
        hosts: [unreachableHost, ...huggingFaceFirst],
        fetcher: fetcher,
      );
      expectVerified(
        downloadFile,
        await models.load(downloadFile).timeout(_noHang),
      );
      expect(fetcher.hosts.take(2), ['127.0.0.1', 'huggingface.co']);
      expect(fetcher.downloads, [downloadFile]);
      expect(fetcher.notFound, isEmpty);
    }, timeout: _networkTimeout);

    test('a 404 on the first host falls back to Hugging Face', () async {
      final fetcher = _CountingFetcher();
      final models = CatModels.download(
        hosts: [missingFolderHost, ...huggingFaceFirst],
        fetcher: fetcher,
      );
      expectVerified(
        downloadFile,
        await models.load(downloadFile).timeout(_noHang),
      );
      expect(fetcher.hosts.take(2), [
        'raw.githubusercontent.com',
        'huggingface.co',
      ]);
      expect(fetcher.downloads, [downloadFile]);
      // The first host's only 404, unless it failed in another way.
      expect(
        fetcher.notFound.map((u) => u.host),
        anyOf(isEmpty, ['raw.githubusercontent.com']),
      );
    }, timeout: _networkTimeout);

    test('an animal_detection file resolves to its own package host', () async {
      final fetcher = _CountingFetcher();
      final models = CatModels.download(
        attemptsPerHost: _attempts,
        hosts: [huggingFaceHost],
        fetcher: fetcher,
      );
      expectVerified(
        classifierFile,
        await models.load(classifierFile).timeout(_noHang),
      );
      expect(fetcher.hosts, ['huggingface.co']);
      expect(fetcher.urls.first.path, contains('animal_detection-models'));
    }, timeout: _networkTimeout);

    test('a file no configured host carries fails with notFound', () async {
      final models = CatModels.download(hosts: [huggingFaceHost]);
      final error = await _failure(models.load(bundledFile));
      expect(error.reason, ModelErrorReason.notFound);
    });

    test('an unreachable host alone fails with offline and the fix', () async {
      final models = CatModels.download(
        hosts: const [unreachableHost],
        attemptsPerHost: 1,
      );
      final error = await _failure(models.load(downloadFile));
      expect(error.reason, ModelErrorReason.offline);
      expect(error.message, contains('CORS'));
    });
  });

  // The real hosts do this now and then. Fake hosts do it in every run, so
  // the checks of the download tests above are known to hold when it happens.
  group('hosts that fail for a moment', () {
    const hosts = ['https://first.example.com', 'https://second.example.com'];
    final retryDelay = ModelProvider.debugRetryDelay;
    late Map<String, Uint8List> files;

    setUp(() async {
      ModelProvider.debugRetryDelay = const Duration(milliseconds: 1);
      files = {bundledFile: await CatModels.bundled().load(bundledFile)};
      await clearDownloads();
    });
    tearDown(() async {
      ModelProvider.debugRetryDelay = retryDelay;
      await clearDownloads();
    });

    for (final fault in _Fault.values) {
      for (final recovers in [true, false]) {
        final what = recovers ? 'once' : 'until the next host serves the file';

        test('${fault.name} $what: still one download', () async {
          _CountingFetcher newFetcher() => _CountingFetcher(
            _FakeHosts(
              files,
              fault: fault,
              fails: (uri, attempt) =>
                  uri.host == 'first.example.com' &&
                  (attempt == 1 || !recovers),
            ),
          );
          // A second try at the first host, or three there and one at the
          // second host.
          final requests = recovers ? 2 : 4;

          var fetcher = newFetcher();
          var models = CatModels.download(hosts: hosts, fetcher: fetcher);
          final events = <ModelDownloadProgress>[];
          await models
              .download([bundledFile], onProgress: events.add)
              .timeout(_noHang);
          expect(events.last.fraction, 1.0);
          expect(_timesBack(events), lessThan(requests));
          expect(fetcher.downloads, [bundledFile]);
          expect(fetcher.requests, requests);

          await clearDownloads();
          fetcher = newFetcher();
          models = CatModels.download(hosts: hosts, fetcher: fetcher);
          final results = await Future.wait([
            models.load(bundledFile),
            models.load(bundledFile),
          ]).timeout(_noHang);
          expect(fetcher.downloads, [bundledFile]);
          expect(fetcher.requests, requests);
          for (final bytes in results) {
            expectVerified(bundledFile, bytes);
          }
        }, timeout: _networkTimeout);
      }

      test('${fault.name} once for a file the host does not have', () async {
        final models = CatModels.download(
          hosts: [hosts.first],
          fetcher: _FakeHosts(
            {},
            fault: fault,
            fails: (uri, attempt) => attempt == 1,
          ),
        );
        final error = await _failure(models.load(bundledFile));
        expect(error.file, bundledFile);
        expect(error.attempts, hasLength(2));
        expect(error.attempts.last.reason, ModelErrorReason.notFound);
      });
    }

    test('a file no host has fails with notFound', () async {
      final fetcher = _CountingFetcher(_FakeHosts({}));
      final models = CatModels.download(hosts: hosts, fetcher: fetcher);
      final error = await _failure(models.load(bundledFile));
      expect(error.reason, ModelErrorReason.notFound);
      expect(error.file, bundledFile);
      expect(fetcher.requests, 2, reason: 'a 404 is not retried');
    });

    test('a 404 on the first host: the second is asked at once', () async {
      final fetcher = _CountingFetcher(
        _FakeHosts(files, emptyHost: 'first.example.com'),
      );
      final models = CatModels.download(hosts: hosts, fetcher: fetcher);
      expectVerified(
        bundledFile,
        await models.load(bundledFile).timeout(_noHang),
      );
      expect(fetcher.hosts, ['first.example.com', 'second.example.com']);
      expect(fetcher.requests, 2, reason: 'a 404 is not retried');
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

/// The app's real asset bundle with the model files in
/// assets/cat_detection/models/ (the layout before the animal files moved
/// to their owner's folder) and nothing in assets/animal_detection/models/.
class _OldLayoutBundle extends CachingAssetBundle {
  final List<String> served = [];

  @override
  Future<ByteData> load(String key) async {
    if (key.startsWith('$catFolder/')) {
      served.add(key);
      return rootBundle.load(
        '$animalFolder/${key.substring(catFolder.length + 1)}',
      );
    }
    throw FlutterError('Unable to load asset: "$key".');
  }
}

/// The built-in fetcher (or another one), recording what the loader asks for
/// and what arrives.
///
/// The real hosts fail for a moment now and then. The loader then asks again,
/// or asks the next host, so one download can take several requests. The tests
/// therefore count [downloads], and use [requests] to show that nothing more
/// was asked for.
class _CountingFetcher extends ModelFetcher {
  _CountingFetcher([ModelFetcher? inner])
    : _inner = inner ?? ModelFetcher.platform();

  final ModelFetcher _inner;

  /// Every request, in order.
  final List<Uri> urls = [];

  /// The name of each file that arrived whole, once per download.
  final List<String> downloads = [];

  /// The requests answered with a 404.
  final List<Uri> notFound = [];

  int get requests => urls.length;

  /// The hosts, in the order they were first asked.
  List<String> get hosts => {for (final uri in urls) uri.host}.toList();

  @override
  Future<ModelFetchResponse> get(Uri uri) async {
    urls.add(uri);
    final response = await _inner.get(uri);
    if (response.statusCode == 404) notFound.add(uri);
    if (response.statusCode != 200) return response;
    final name = uri.pathSegments.last;
    final size = CatModels.files.firstWhere((f) => f.name == name).sizeBytes;
    var received = 0;
    return ModelFetchResponse(
      statusCode: response.statusCode,
      contentLength: response.contentLength,
      body: response.body.map((chunk) {
        final before = received;
        received += chunk.length;
        if (before < size && received >= size) downloads.add(name);
        return chunk;
      }),
    );
  }
}

/// How often the progress in [events] goes back: only a retry may do that, as
/// it starts the file again.
int _timesBack(List<ModelDownloadProgress> events) {
  var times = 0;
  for (var i = 1; i < events.length; i++) {
    if (events[i].fraction < events[i - 1].fraction) times++;
  }
  return times;
}

/// What can go wrong at a host for a moment.
enum _Fault { http429, http500, http503, droppedConnection, cutBody, timeout }

/// Fake hosts that serve [files] and answer 404 for any other file, except
/// that each request [fails] picks ends in [fault].
class _FakeHosts extends ModelFetcher {
  _FakeHosts(
    this.files, {
    this.fault = _Fault.http500,
    this.fails = _neverFails,
    this.emptyHost,
  });

  final Map<String, Uint8List> files;
  final _Fault fault;
  final bool Function(Uri uri, int attempt) fails;

  /// A host that has none of the files.
  final String? emptyHost;

  final Map<Uri, int> _requests = {};

  static bool _neverFails(Uri uri, int attempt) => false;

  @override
  Future<ModelFetchResponse> get(Uri uri) async {
    final attempt = _requests[uri] = (_requests[uri] ?? 0) + 1;
    final bytes = uri.host == emptyHost ? null : files[uri.pathSegments.last];
    if (!fails(uri, attempt)) {
      return bytes == null ? _status(404) : _file(bytes);
    }
    return switch (fault) {
      _Fault.http429 => _status(429),
      _Fault.http500 => _status(500),
      _Fault.http503 => _status(503),
      _Fault.droppedConnection => throw Exception('connection dropped'),
      _Fault.cutBody => _file(bytes ?? Uint8List(1000), cut: true),
      _Fault.timeout => throw TimeoutException('no answer'),
    };
  }

  static ModelFetchResponse _status(int code) =>
      ModelFetchResponse(statusCode: code, body: const Stream.empty());

  static ModelFetchResponse _file(Uint8List bytes, {bool cut = false}) =>
      ModelFetchResponse(
        statusCode: 200,
        contentLength: bytes.length,
        body: _chunks(bytes, cut: cut),
      );

  static Stream<List<int>> _chunks(
    Uint8List bytes, {
    required bool cut,
  }) async* {
    final quarter = bytes.length ~/ 4;
    yield Uint8List.sublistView(bytes, 0, quarter);
    yield Uint8List.sublistView(bytes, quarter, 2 * quarter);
    if (cut) throw Exception('connection dropped');
    yield Uint8List.sublistView(bytes, 2 * quarter);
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
