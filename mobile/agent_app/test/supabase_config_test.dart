// Which server address and key the app will use. This check, not Android's
// network settings, keeps a release build from using unencrypted HTTP.
// Every address and key here is invented.

import 'package:agent/pairing/supabase_config.dart';
import 'package:flutter_test/flutter_test.dart';

const String _key = 'sb_publishable_invented';

SupabaseConfig? _read(
  String url, {
  String key = _key,
  required bool debugBuild,
}) =>
    SupabaseConfig.read(
      url: url,
      publishableKey: key,
      debugBuild: debugBuild,
    );

void main() {
  group('https is accepted in every build', () {
    for (final debugBuild in [true, false]) {
      for (final url in [
        'https://floatwatch.example.com',
        'https://floatwatch.example.com:8443',
      ]) {
        test('$url, debug build: $debugBuild', () {
          final config = _read(url, debugBuild: debugBuild);
          expect(config?.url, url);
          expect(config?.publishableKey, _key);
        });
      }
    }
  });

  group('http to this phone itself is accepted in debug builds only', () {
    for (final url in [
      'http://127.0.0.1:54421',
      'http://127.0.0.1',
      'http://localhost:54421',
      'http://localhost',
    ]) {
      test('$url in a debug build', () {
        expect(_read(url, debugBuild: true)?.url, url);
      });
      test('$url in a release build is refused', () {
        expect(_read(url, debugBuild: false), isNull);
      });
    }
  });

  group('refused in every build', () {
    final refused = <String, String>{
      'http to a domain': 'http://floatwatch.example.com',
      'http in capitals': 'HTTP://floatwatch.example.com',
      'http to a Wi-Fi address': 'http://192.168.1.20:54421',
      'http to the emulator address': 'http://10.0.2.2:54421',
      'http to every address': 'http://0.0.0.0:54421',
      'a name that begins like this phone': 'http://127.0.0.1.example.com',
      'a name that begins with localhost': 'http://localhost.example.com',
      'a name that ends with localhost': 'http://example.localhost',
      'this phone as a user name': 'http://localhost@example.com',
      'this phone as a user name and password':
          'http://127.0.0.1:54421@example.com',
      'a user name with https': 'https://someone@floatwatch.example.com',
      'empty text': '',
      'only spaces': '   ',
      'no http or https': 'floatwatch.example.com',
      'an address and port only': '127.0.0.1:54421',
      'another kind of link': 'ftp://floatwatch.example.com',
      'https without an address': 'https://',
      'a path': 'https://floatwatch.example.com/rest/v1',
      'a question mark': 'https://floatwatch.example.com?a=b',
      'a hash': 'https://floatwatch.example.com#a',
      // Dart itself accepts these four: it turns a space or a line break in
      // the name into %20 or %0A, and ignores an empty "?" or "#".
      'a line break at the end': 'https://floatwatch.example.com\n',
      'a space in the name': 'https://floatwatch .example.com',
      'only a question mark at the end': 'https://floatwatch.example.com?',
      'only a hash at the end': 'https://floatwatch.example.com#',
      'text that is not an address': 'https://[not an address',
      'the placeholder of the example file': 'YOUR_SUPABASE_URL',
    };
    refused.forEach((name, url) {
      test(name, () {
        expect(_read(url, debugBuild: true), isNull);
        expect(_read(url, debugBuild: false), isNull);
      });
    });
  });

  test('one slash at the end is removed', () {
    expect(
      _read('https://floatwatch.example.com/', debugBuild: false)?.url,
      'https://floatwatch.example.com',
    );
  });

  group('a key is refused when it is', () {
    final refused = <String, String>{
      'empty': '',
      'only spaces': '   ',
      'a secret key': 'sb_secret_invented',
      'an old-style key': 'eyJinvented',
      'only the prefix': 'sb_publishable_',
      'a secret key after a publishable one': '$_key sb_secret_invented',
      'followed by a line break': '$_key\n',
      'the placeholder of the example file': 'YOUR_PUBLISHABLE_KEY',
    };
    refused.forEach((name, key) {
      test(name, () {
        expect(
          _read('https://floatwatch.example.com', key: key, debugBuild: true),
          isNull,
        );
      });
    });
  });

  test('printing the config never shows the key', () {
    final config = _read('https://floatwatch.example.com', debugBuild: true);
    expect(config, isNotNull);
    expect('$config', isNot(contains('invented')));
    expect('$config', isNot(contains('sb_publishable_')));
  });
}
