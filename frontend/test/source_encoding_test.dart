import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Dart source contains no broken Vietnamese text markers', () {
    final files = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'));
    final brokenVietnamese = RegExp(r'[A-Za-zÀ-ỹ]\?[A-Za-zÀ-ỹ]');
    final markers = [
      String.fromCharCode(0xfffd),
      String.fromCharCode(0x00c3),
      String.fromCharCode(0x00c2),
      '${String.fromCharCode(0x00e1)}${String.fromCharCode(0x00ba)}',
      '${String.fromCharCode(0x00e1)}${String.fromCharCode(0x00bb)}',
    ];
    final failures = <String>[];

    for (final file in files) {
      final lines = file.readAsLinesSync();
      for (var index = 0; index < lines.length; index++) {
        final line = lines[index];
        final isKnownBackendStatus = line.contains('ĐÃ_TẠO');
        if (brokenVietnamese.hasMatch(line) ||
            markers.any((marker) => line.contains(marker) && !isKnownBackendStatus)) {
          failures.add('${file.path}:${index + 1}: $line');
        }
      }
    }

    expect(failures, isEmpty, reason: failures.join('\n'));
  });
}
