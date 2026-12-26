import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:musicapp/database.dart';
import 'package:musicapp/main.dart';

class DynamicsSettings {
  static const defaults = DynamicsSettings(
    enabled: true,
    thresholdDb: -26,
    ratio: 4,
    makeupGainDb: 5,
  );

  final bool enabled;
  final double thresholdDb;
  final double ratio;
  final double makeupGainDb;

  const DynamicsSettings({
    required this.enabled,
    required this.thresholdDb,
    required this.ratio,
    required this.makeupGainDb,
  });

  DynamicsSettings copyWith({
    bool? enabled,
    double? thresholdDb,
    double? ratio,
    double? makeupGainDb,
  }) {
    return DynamicsSettings(
      enabled: enabled ?? this.enabled,
      thresholdDb: thresholdDb ?? this.thresholdDb,
      ratio: ratio ?? this.ratio,
      makeupGainDb: makeupGainDb ?? this.makeupGainDb,
    );
  }
}

class AudioDynamicsController {
  static const _channel = MethodChannel('de.stschiff.musicapp/audio_dynamics');

  final AudioPlayer player;
  StreamSubscription<int?>? _sessionSubscription;

  DynamicsSettings settings = DynamicsSettings.defaults;
  int? audioSessionId;
  bool supported = false;
  bool initialized = false;
  String? error;

  AudioDynamicsController(this.player) {
    _initialize();
  }

  Future<void> _initialize() async {
    if (!Platform.isAndroid) {
      initialized = true;
      return;
    }

    try {
      supported = await _channel.invokeMethod<bool>('isSupported') ?? false;
      final enabled = await getConfigDouble('compressor_enabled');
      final thresholdDb = await getConfigDouble('compressor_threshold_db');
      final ratio = await getConfigDouble('compressor_ratio');
      final makeupGainDb = await getConfigDouble('compressor_makeup_gain_db');
      settings = DynamicsSettings(
        enabled: enabled == null ? true : enabled >= 1,
        thresholdDb: thresholdDb ?? DynamicsSettings.defaults.thresholdDb,
        ratio: ratio ?? DynamicsSettings.defaults.ratio,
        makeupGainDb: makeupGainDb ?? DynamicsSettings.defaults.makeupGainDb,
      );
      _sessionSubscription =
          player.androidAudioSessionIdStream.listen(_onSessionChanged);
      await _apply();
    } on PlatformException catch (exception) {
      error = exception.message ?? exception.code;
      logger.warning('Audio dynamics initialization failed: $error');
    } finally {
      initialized = true;
    }
  }

  Future<void> update(DynamicsSettings newSettings) async {
    settings = newSettings;
    error = null;
    await Future.wait([
      setConfigDouble('compressor_enabled', newSettings.enabled ? 1.0 : 0.0),
      setConfigDouble('compressor_threshold_db', newSettings.thresholdDb),
      setConfigDouble('compressor_ratio', newSettings.ratio),
      setConfigDouble('compressor_makeup_gain_db', newSettings.makeupGainDb),
    ]);
    await _apply();
  }

  Future<void> _onSessionChanged(int? sessionId) async {
    audioSessionId = sessionId;
    await _apply();
  }

  Future<void> _apply() async {
    if (!Platform.isAndroid || !supported) {
      return;
    }

    try {
      await _channel.invokeMethod<void>('configure', {
        'enabled': settings.enabled,
        'thresholdDb': settings.thresholdDb,
        'ratio': settings.ratio,
        'makeupGainDb': settings.makeupGainDb,
        'audioSessionId': audioSessionId ?? player.androidAudioSessionId,
      });
      error = null;
    } on PlatformException catch (exception) {
      error = exception.message ?? exception.code;
      logger.warning('Audio dynamics configuration failed: $error');
    }
  }

  Future<void> dispose() async {
    await _sessionSubscription?.cancel();
    if (Platform.isAndroid) {
      await _channel.invokeMethod<void>('release');
    }
  }
}
