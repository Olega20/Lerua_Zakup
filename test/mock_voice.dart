import 'dart:ui' show AppLifecycleState;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/voice.dart';

class MockVoice {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  int id = -1, revision = 0;
  final bias = <String>[];
  Future<void> start({
    bool unified = false,
    bool ready = true,
    bool play = true,
    Future<void> Function()? enable,
  }) async {
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    messenger.setMockMethodCallHandler(VoiceController.channel, (call) async {
      if (call.method == 'context') {
        final args = call.arguments as List;
        bias.add(args[1] as String);
        if (args.length > 2) revision = args[2] as int;
      }
      if (call.method == 'question') return play;
      if (call.method == 'continuous') return true;
      if (call.method == 'start') {
        id = call.arguments as int;
        revision = 0;
      }
      return null;
    });
    addTearDown(() async {
      await voice.stop();
      messenger.setMockMethodCallHandler(VoiceController.channel, null);
    });
    await (enable ?? () => voice.start(unified: unified))();
    if (ready) await event('ready');
  }

  Future<void> event(
    String type, [
    String phrase = '',
    int seq = 1,
    int? contextRevision,
  ]) async {
    await messenger.handlePlatformMessage(
      VoiceController.channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall(type, [id, seq, phrase, contextRevision ?? revision]),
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
