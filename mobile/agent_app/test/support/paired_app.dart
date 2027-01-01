// The app as it opens on a paired phone, for the tests of the capture status
// screen. Without a server, so nothing changes the phone's state meanwhile.

import 'package:agent/main.dart';
import 'package:flutter/widgets.dart';

import 'fake_pairing.dart';

Future<Widget> pairedApp() => prepareApp(
      phone: FakePairing().phone..pairedBefore('device-a'),
      connect: () async => null,
    );
