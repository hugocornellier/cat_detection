// Reads the NOTICE file, so it runs on the VM only.
@TestOn('vm')
library;

import 'dart:io';

import 'package:cat_detection/src/model_notice.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the registered notice is the NOTICE file', () {
    expect(catModelNotice, File('NOTICE').readAsStringSync());
  });

  test('the notice is registered once, under cat_detection models', () async {
    registerCatModelNotice();
    registerCatModelNotice();
    final entries = await LicenseRegistry.licenses
        .where((e) => e.packages.contains('cat_detection models'))
        .toList();
    expect(entries, hasLength(1));
    final text = entries.single.paragraphs.map((p) => p.text).join('\n');
    expect(text, contains('CC BY-NC 4.0'));
  });
}
