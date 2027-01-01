// Which server the app talks to: the address and the publishable key that were
// built into it.

import 'package:flutter/foundation.dart';

/// A checked server address and key. There is no way to make one that has not
/// passed the checks in [SupabaseConfig.read].
class SupabaseConfig {
  const SupabaseConfig._(this.url, this.publishableKey);

  /// For example `https://name.example.com`, with no slash at the end.
  final String url;

  /// Safe to have in an app, but never printed or logged.
  final String publishableKey;

  /// Letters, digits, dots and hyphens. Dart turns a space or a line break in
  /// a host name into %20 or %0A, which this refuses.
  static final RegExp _hostName = RegExp(r'^[A-Za-z0-9.-]+$');

  /// Refuses secret keys and the old-style keys that begin with "eyJ".
  static final RegExp _publishable = RegExp(r'^sb_publishable_\S+$');

  /// This phone itself. `adb reverse` leads it to the computer's local stack.
  static const Set<String> _thisPhone = {'127.0.0.1', 'localhost'};

  /// The values given with `--dart-define-from-file`, or null when they are
  /// missing or refused.
  static SupabaseConfig? fromBuild() => read(
        url: const String.fromEnvironment('SUPABASE_URL'),
        publishableKey: const String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY'),
        debugBuild: kDebugMode,
      );

  /// Null when [url] or [publishableKey] may not be used.
  ///
  /// HTTPS is accepted in every build. Unencrypted HTTP is accepted only in a
  /// debug build and only to this phone itself. This check is what keeps a
  /// release build from using HTTP: Android's own network settings may not
  /// cover connections made by Dart.
  static SupabaseConfig? read({
    required String url,
    required String publishableKey,
    required bool debugBuild,
  }) {
    if (!_publishable.hasMatch(publishableKey)) return null;

    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    final encrypted = uri.isScheme('https');
    final local =
        debugBuild && uri.isScheme('http') && _thisPhone.contains(uri.host);
    if (!encrypted && !local) return null;

    // An address only: anything more is a mistake, or hides the real host.
    if (!_hostName.hasMatch(uri.host) ||
        uri.userInfo.isNotEmpty ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasQuery ||
        uri.hasFragment) {
      return null;
    }

    // Built from the checked parts, so nothing unchecked is passed on.
    final port = uri.hasPort ? ':${uri.port}' : '';
    return SupabaseConfig._('${uri.scheme}://${uri.host}$port', publishableKey);
  }

  @override
  String toString() => 'SupabaseConfig($url)';
}
