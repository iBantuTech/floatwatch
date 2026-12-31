// The screen where the worker types or pastes the owner's pairing code. Shown
// while the phone is not paired, or no longer paired.
//
// The code is never logged or saved. It goes from the field to the service and
// nowhere else, and no message repeats what was typed.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'pairing_phone.dart';
import 'pairing_service.dart';

const String _notACode = 'That doesn\'t look like a pairing code';
const String _codeInvalid =
    'This code didn\'t work. It may be used, expired or mistyped. '
    'Ask the owner for a new one.';
const String _alreadyPaired = 'This phone is already paired.';
const String _notAllowed = 'This phone can\'t be paired with this account.';
const String _noConnection = 'No connection. Try again when you\'re online.';
const String _failed = 'Pairing failed. Try again.';
const String _inboxUnreadable =
    'This phone\'s messages couldn\'t be read. '
    'Allow SMS access and try again.';
const String _smsNeeded =
    'FloatWatch needs SMS access to read EcoCash messages. '
    'If Android no longer asks, open the app settings and allow SMS.';
const String _notSetUp =
    'This app isn\'t set up correctly. Contact FloatWatch support.';

/// Reports what happens; which screen is shown is decided by the app around it.
class PairingScreen extends StatefulWidget {
  const PairingScreen({
    super.key,
    required this.service,
    required this.phone,
    required this.status,
    required this.startResult,
    required this.onRetryStart,
    required this.onChanged,
    required this.onShowStatus,
  });

  final PairingService service;
  final PairingPhone phone;

  /// What the phone has saved: not paired, or ended.
  final PairingStatus status;

  /// What the check at app start gave. Null while it is still running.
  final StartResult? startResult;

  /// Runs the check at app start again.
  final VoidCallback onRetryStart;

  /// The phone is paired now. Called once per pairing, also when this screen
  /// was closed meanwhile.
  final VoidCallback onChanged;

  final VoidCallback onShowStatus;

  @override
  State<PairingScreen> createState() => _PairingScreenState();
}

class _PairingScreenState extends State<PairingScreen>
    with WidgetsBindingObserver {
  final TextEditingController _code = TextEditingController();

  late bool _smsPermission = widget.status.smsPermission;
  bool _running = false;

  /// About the last try or the check at app start, whichever came last.
  String? _message;

  /// [_message] is about the check, which can be run again.
  bool _canRetryStart = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _takeStartResult();
  }

  @override
  void didUpdateWidget(PairingScreen old) {
    super.didUpdateWidget(old);
    if (widget.status != old.status) {
      _smsPermission = widget.status.smsPermission;
    }
    if (widget.startResult != old.startResult) _takeStartResult();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _code.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The worker may have allowed SMS in the settings.
    if (state == AppLifecycleState.resumed) unawaited(_onResumed());
  }

  void _takeStartResult() {
    // A try that is running will have a newer answer.
    if (_running) return;
    final message = switch (widget.startResult) {
      StartResult.noConnection => _noConnection,
      StartResult.failed || StartResult.statusUnavailable => _failed,
      _ => null,
    };
    // Without news from the check, a message about the last try stays.
    if (message == null && !_canRetryStart) return;
    _message = message;
    _canRetryStart = message != null;
  }

  Future<void> _onResumed() async {
    final allowed = await _readSmsPermission();
    if (allowed == null || !mounted) return;
    setState(() {
      _smsPermission = allowed;
      if (allowed && _message == _smsNeeded) _message = null;
    });
  }

  /// Null when the phone does not say.
  Future<bool?> _readSmsPermission() async {
    try {
      final status = await widget.phone
          .getPairing()
          .timeout(PairingService.defaultTimeout);
      return status.smsPermission;
    } on PairingPhoneException {
      return null;
    } on TimeoutException {
      return null;
    }
  }

  /// Nothing on the screen waits for this: Android may never answer.
  Future<void> _allowSms() async {
    bool allowed;
    try {
      allowed = await widget.phone.requestSmsPermission();
    } on PairingPhoneException {
      allowed = false;
    }
    if (!mounted) return;
    setState(() {
      _smsPermission = allowed;
      if (!allowed) {
        _message = _smsNeeded;
        _canRetryStart = false;
      } else if (_message == _smsNeeded) {
        _message = null;
      }
    });
  }

  Future<void> _openSettings() async {
    try {
      await widget.phone.openAppSettings();
    } on PairingPhoneException {
      // The sentence on the screen says where to go.
    }
  }

  Future<void> _pair() async {
    if (_running) return;
    // Taken now: the screen may be closed before the try ends.
    final onChanged = widget.onChanged;
    setState(() {
      _running = true;
      _message = null;
      _canRetryStart = false;
    });

    final result = await widget.service.pair(_code.text);
    // The service says access is missing; the phone knows how it is now.
    final allowed = result == PairResult.smsAccessNeeded
        ? await _readSmsPermission() ?? false
        : null;
    // The app must hear of a pairing even when this screen is gone. Otherwise
    // it could go on showing a new pairing screen on a paired phone.
    if (result == PairResult.paired) onChanged();
    if (!mounted) return;

    setState(() {
      _running = false;
      _message = switch (result) {
        PairResult.paired => null,
        PairResult.notSetUp => _notSetUp,
        PairResult.notACode => _notACode,
        PairResult.smsAccessNeeded => _smsNeeded,
        PairResult.inboxUnreadable => _inboxUnreadable,
        PairResult.codeInvalid => _codeInvalid,
        PairResult.alreadyPaired => _alreadyPaired,
        PairResult.notAllowed => _notAllowed,
        PairResult.noConnection => _noConnection,
        PairResult.failed => _failed,
      };
      if (allowed != null) _smsPermission = allowed;
      // After "No connection" the code may still be good, and it is long to
      // type again.
      if (result != PairResult.noConnection) _code.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final setUp = widget.startResult != StartResult.notSetUp;
    final message = setUp ? _message : _notSetUp;
    final aboutSms = message == _smsNeeded || message == _inboxUnreadable;
    const gap = SizedBox(height: 16);

    return Scaffold(
      appBar: AppBar(title: const Text('Pair this phone')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.status.phase == PairingPhase.ended) ...[
              Text(_endedText(widget.status.endReason)),
              TextButton(
                onPressed: widget.onShowStatus,
                child: const Text('Capture status'),
              ),
              gap,
            ],
            if (!_smsPermission) ...[
              FilledButton(
                onPressed: _allowSms,
                child: const Text('Allow SMS access'),
              ),
              gap,
            ],
            TextField(
              controller: _code,
              readOnly: _running,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              decoration: const InputDecoration(
                labelText: 'Pairing code from the owner',
                border: OutlineInputBorder(),
              ),
            ),
            gap,
            // On with an empty field too: a pairing that was cut off is
            // finished without the code.
            FilledButton(
              onPressed: setUp && _smsPermission && !_running ? _pair : null,
              child: const Text('Pair'),
            ),
            if (_running) ...[gap, const Text('Pairing…')],
            if (message != null) ...[gap, Text(message)],
            if (aboutSms)
              TextButton(
                onPressed: _openSettings,
                child: const Text('Open app settings'),
              ),
            if (setUp && _canRetryStart)
              TextButton(
                onPressed: widget.onRetryStart,
                child: const Text('Try again'),
              ),
          ],
        ),
      ),
    );
  }

  static String _endedText(EndReason? reason) => switch (reason) {
        EndReason.unpaired =>
          'This phone was unpaired by the owner. '
              'Enter a new code to pair again.',
        EndReason.signInLost =>
          'This phone\'s sign-in was lost. Enter a new code to pair again.',
        null => 'Enter a new code to pair again.',
      };
}
