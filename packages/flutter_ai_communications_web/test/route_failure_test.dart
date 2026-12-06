import 'dart:async';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_ai_communications_web/src/route_failure.dart';
import 'package:flutter_test/flutter_test.dart';

/// Stands in for a browser `DOMException` or `JSError`: thrown by JS interop,
/// and neither an `Exception` nor an `Error` in Dart.
final class _JsStyleFailure {
  @override
  String toString() => 'NotSupportedError: createMediaStreamSource';
}

void main() {
  group('asRouteFailure', () {
    test(
      'a JS-style failure that is not an Exception becomes route_failed',
      () {
        expect(
          asRouteFailure(() async => throw _JsStyleFailure()),
          throwsA(
            isA<PlatformException>()
                .having((e) => e.code, 'code', 'route_failed')
                .having(
                  (e) => e.details,
                  'details',
                  contains('createMediaStreamSource'),
                ),
          ),
        );
      },
    );

    test('an Error from the graph code becomes route_failed', () {
      expect(
        asRouteFailure(() async => throw StateError('capture stream missing')),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'route_failed',
          ),
        ),
      );
    });

    test('an Exception becomes route_failed', () {
      expect(
        asRouteFailure(() async => throw TimeoutException('resume')),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'route_failed',
          ),
        ),
      );
    });

    test('a PlatformException passes through unchanged', () {
      final original = PlatformException(code: 'other', message: 'm');
      expect(
        asRouteFailure(() async => throw original),
        throwsA(same(original)),
      );
    });

    test('success completes normally', () async {
      var ran = false;
      await asRouteFailure(() async => ran = true);
      expect(ran, isTrue);
    });
  });
}
