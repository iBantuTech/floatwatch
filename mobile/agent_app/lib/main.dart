import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'debug_capture_screen.dart';

// Keeps the background entry point in release builds (see capture_entry.dart).
export 'capture_entry.dart' show captureMain;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  _startCatchUp();
  runApp(const MyApp());
}

/// Opening the app runs the capture job, which catches up on messages that
/// arrived while the app could not be woken (for example after a force-stop).
Future<void> _startCatchUp() async {
  try {
    await statusChannel.invokeMethod<void>('enqueueCapture');
  } on PlatformException {
    // The app still opens; the next SMS or app start tries again.
  } on MissingPluginException {
    // Same.
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'FloatWatch Agent',
      theme: ThemeData(
        colorScheme: .fromSeed(seedColor: Colors.deepPurple),
      ),
      home: const DebugCaptureScreen(),
    );
  }
}
