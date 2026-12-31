import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'debug_capture_screen.dart';
import 'pairing/pairing_phone.dart';
import 'pairing/pairing_screen.dart';
import 'pairing/pairing_server.dart';
import 'pairing/pairing_service.dart';

// Keeps the background entry point in release builds (see capture_entry.dart).
export 'capture_entry.dart' show captureMain;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    await prepareApp(
      phone: const ChannelPairingPhone(),
      connect: connectToServer,
    ),
  );
}

/// The steps before the first frame. The saved state is read here, so that a
/// paired phone opens on its capture status at once.
///
/// [connect] starts the connection to the server. It gives null when the app
/// was built without a usable address, and throws when the start failed.
Future<Widget> prepareApp({
  required PairingPhone phone,
  required Future<PairingServer?> Function() connect,
}) async {
  unawaited(_startCatchUp());
  return MyApp(phone: phone, connect: connect, saved: await _readSaved(phone));
}

/// Opening the app runs the capture job, which catches up on messages that
/// arrived while the app could not be woken (for example after a force-stop).
/// The job itself checks that the phone is paired.
Future<void> _startCatchUp() async {
  try {
    await statusChannel.invokeMethod<void>('enqueueCapture');
  } on PlatformException {
    // The app still opens; the next SMS or app start tries again.
  } on MissingPluginException {
    // Same.
  }
}

/// What the phone has saved about its pairing, or null when it can't be read.
Future<PairingStatus?> _readSaved(PairingPhone phone) async {
  try {
    return await phone.getPairing().timeout(PairingService.defaultTimeout);
  } on PairingPhoneException {
    return null;
  } on TimeoutException {
    return null;
  }
}

class MyApp extends StatelessWidget {
  const MyApp({
    super.key,
    required this.phone,
    required this.connect,
    required this.saved,
  });

  final PairingPhone phone;
  final Future<PairingServer?> Function() connect;

  /// The saved state as the app opens; null when it could not be read.
  final PairingStatus? saved;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'FloatWatch Agent',
      theme: ThemeData(
        colorScheme: .fromSeed(seedColor: Colors.deepPurple),
      ),
      home: _Home(phone: phone, connect: connect, saved: saved),
    );
  }
}

/// Chooses the screen. Only the phone's saved state decides whether that is
/// the capture status or the pairing screen, never the result of a check or of
/// a pairing alone.
class _Home extends StatefulWidget {
  const _Home({
    required this.phone,
    required this.connect,
    required this.saved,
  });

  final PairingPhone phone;
  final Future<PairingServer?> Function() connect;
  final PairingStatus? saved;

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  /// The saved state, or null when it could not be read.
  late PairingStatus? _status = widget.saved;

  /// "Try again" is reading the saved state.
  bool _loading = false;

  /// How many reads of the saved state were begun. Only the newest one counts:
  /// an older one may be answered later.
  int _reads = 0;

  /// The start of the connection that is under way, or the one that worked.
  Future<PairingServer?>? _connecting;
  bool _connectFailed = false;

  /// Null until the connection is there.
  PairingService? _service;

  /// The check at app start. Its result is null while it runs.
  bool _checking = false;
  StartResult? _startResult;

  bool get _paired => _status?.phase == PairingPhase.paired;

  @override
  void initState() {
    super.initState();
    // Without the saved state the server is left alone.
    if (_status != null) unawaited(_start());
  }

  /// Connects when that has not been done yet, then runs the check.
  Future<void> _start() async {
    if (_service == null) {
      if (_connectFailed) setState(() => _connectFailed = false);
      final PairingServer? server;
      try {
        server = await _connect().timeout(PairingService.defaultTimeout);
      } catch (_) {
        // Never "not set up", and never the end of a pairing.
        if (mounted) setState(() => _connectFailed = true);
        return;
      }
      if (!mounted) return;
      setState(() {
        _service ??= PairingService(server: server, phone: widget.phone);
      });
    }
    await _check();
  }

  /// Joins a start that is still under way: a second one beside it would come
  /// back without the saved sign-in. After a failure a new one may begin.
  Future<PairingServer?> _connect() =>
      _connecting ??= widget.connect().onError<Object>((error, stack) {
        _connecting = null;
        Error.throwWithStackTrace(error, stack);
      });

  Future<void> _check() async {
    final service = _service;
    if (service == null || _checking) return;
    _checking = true;
    if (_startResult != null) setState(() => _startResult = null);

    final readsBefore = _reads;
    final result = await service.checkAtStart();
    _checking = false;
    if (!mounted) return;
    setState(() => _startResult = result);

    if (result == StartResult.statusUnavailable) {
      // The check's own read failed. It counts as a read from when the check
      // began, so a later one is worth more. A paired phone stays as it is.
      if (_reads == readsBefore && !_paired) _show(null);
      return;
    }
    await _read(keepPaired: result != StartResult.ended);
  }

  /// Reads the saved state and shows the screen for it. With [keepPaired], a
  /// failed read does not take a paired phone off its capture status.
  Future<void> _read({bool keepPaired = false}) async {
    final number = ++_reads;
    final status = await _readSaved(widget.phone);
    if (!mounted || number != _reads) return;
    if (status == null && keepPaired && _paired) return;
    _show(status);
  }

  void _show(PairingStatus? status) {
    final changed = status?.phase != _status?.phase;
    setState(() => _status = status);
    // A capture status opened from the pairing screen would hide the change.
    if (changed) Navigator.of(context).popUntil((route) => route.isFirst);
  }

  Future<void> _tryAgain() async {
    if (_status == null) {
      setState(() => _loading = true);
      await _read();
      if (!mounted) return;
      setState(() => _loading = false);
      if (_status == null) return;
    }
    await _start();
  }

  void _openStatus() => unawaited(
        Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const DebugCaptureScreen()),
        ),
      );

  @override
  Widget build(BuildContext context) {
    if (_loading) return const _Starting();
    final status = _status;
    if (status == null) return _Unavailable(onRetry: _tryAgain);
    if (_paired) return const DebugCaptureScreen();

    final service = _service;
    if (service == null) {
      return _connectFailed
          ? _Unavailable(onRetry: _tryAgain)
          : const _Starting();
    }
    return PairingScreen(
      service: service,
      phone: widget.phone,
      status: status,
      startResult: _startResult,
      onRetryStart: _tryAgain,
      onChanged: _read,
      onShowStatus: _openStatus,
    );
  }
}

class _Starting extends StatelessWidget {
  const _Starting();

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: Text('Starting…')));
}

class _Unavailable extends StatelessWidget {
  const _Unavailable({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Status unavailable'),
              const SizedBox(height: 16),
              FilledButton(onPressed: onRetry, child: const Text('Try again')),
            ],
          ),
        ),
      );
}
