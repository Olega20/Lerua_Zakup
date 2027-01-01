import 'dart:ui' show AppLifecycleState;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/voice.dart';

class MockVoice {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  int id = -1;
  final bias = <String>[];
  Future<void> start({
    bool ready = true,
    bool play = true,
    Future<void> Function()? enable,
  }) async {
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    messenger.setMockMethodCallHandler(VoiceController.channel, (call) async {
      if (call.method == 'context')
        bias.add((call.arguments as List)[1] as String);
      if (call.method == 'question') return play;
      if (call.method == 'continuous') return true;
      if (call.method == 'start') id = call.arguments as int;
      return null;
    });
    addTearDown(() async {
      await voice.stop();
      messenger.setMockMethodCallHandler(VoiceController.channel, null);
    });
    await (enable ?? voice.start)();
    if (ready) await event('ready');
  }

  Future<void> event(String type, [String phrase = '', int seq = 1]) async {
    await messenger.handlePlatformMessage(
      VoiceController.channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall(type, [id, seq, phrase]),
      ),
      null,
    );
  }
}

Future<void> speakNext() async {
  final mic = MockVoice();
  await mic.start();
  await mic.event('final', 'Далее');
  await mic.event('final', 'Далее');
  await voice.stop();
}
