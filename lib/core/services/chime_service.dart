import 'dart:io' show Platform;

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/logger.dart';

/// The three soft chimes from the handoff (F-47, prototype `SC-sound.js`).
///
///   ready   a soft two-note rise    a unit connects, Start runs
///   done    a warm three-note fall  a session finishes on its own,
///                                   everyone has had a session on game day
///   attend  one low, gentle note    a unit loses its link mid-session
enum Chime { ready, done, attend }

/// Sounds & alerts settings (More > Sounds & alerts). Stored on the phone.
class SoundPrefs {
  final bool chimes;
  final bool phoneAlerts;
  final bool weeklyCheck;

  const SoundPrefs({
    this.chimes = true,
    this.phoneAlerts = true,
    this.weeklyCheck = true,
  });

  SoundPrefs copyWith({bool? chimes, bool? phoneAlerts, bool? weeklyCheck}) =>
      SoundPrefs(
        chimes: chimes ?? this.chimes,
        phoneAlerts: phoneAlerts ?? this.phoneAlerts,
        weeklyCheck: weeklyCheck ?? this.weeklyCheck,
      );
}

/// Plays the chimes. Each is under a second and quiet.
///
/// Silent mode: on Android the chime plays on the NOTIFICATION sound, so the
/// phone's silent / vibrate mode and its notification volume mute it. On iOS it
/// plays as a system sound (native `hw/chime` channel in AppDelegate), which
/// the ring/silent switch mutes.
///
/// One chime per moment: the same chime inside its gap (ready 4 s, done 60 s,
/// attend 8 s) plays once, so five units connecting is one chime.
class ChimeService {
  ChimeService._();
  static final ChimeService instance = ChimeService._();

  static const _kChimes = 'hw_sound_chimes';
  static const _kAlerts = 'hw_sound_phone_alerts';
  static const _kWeekly = 'hw_sound_weekly_check';

  static const Map<Chime, Duration> _gap = {
    Chime.ready: Duration(seconds: 4),
    Chime.done: Duration(seconds: 60),
    Chime.attend: Duration(seconds: 8),
  };

  static const _channel = MethodChannel('hw/chime');

  SoundPrefs _prefs = const SoundPrefs();
  bool _loaded = false;
  final Map<String, DateTime> _last = {};
  final Map<Chime, AudioPlayer> _players = {};

  /// Off under `flutter test`, so widget tests never touch the audio plugin.
  @visibleForTesting
  static bool enabled =
      kIsWeb || !Platform.environment.containsKey('FLUTTER_TEST');

  SoundPrefs get prefs => _prefs;

  Future<SoundPrefs> load() async {
    if (_loaded) return _prefs;
    try {
      final sp = await SharedPreferences.getInstance();
      _prefs = SoundPrefs(
        chimes: sp.getBool(_kChimes) ?? true,
        phoneAlerts: sp.getBool(_kAlerts) ?? true,
        weeklyCheck: sp.getBool(_kWeekly) ?? true,
      );
      _loaded = true;
    } catch (_) {}
    return _prefs;
  }

  Future<void> save(SoundPrefs p) async {
    _prefs = p;
    _loaded = true;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_kChimes, p.chimes);
      await sp.setBool(_kAlerts, p.phoneAlerts);
      await sp.setBool(_kWeekly, p.weeklyCheck);
    } catch (_) {}
  }

  static String _asset(Chime c) => 'assets/audio/chime_${c.name}.wav';

  /// Play [chime] once for this moment. [key] separates moments of the same
  /// chime (e.g. 'connect' vs 'start'). Never throws.
  Future<bool> play(Chime chime, {String key = '', bool force = false}) async {
    if (!enabled || kIsWeb) return false;
    await load();
    if (!force && !_prefs.chimes) return false;
    final k = '${chime.name}|$key';
    final now = DateTime.now();
    final last = _last[k];
    if (!force && last != null && now.difference(last) < _gap[chime]!) {
      return false;
    }
    _last[k] = now;
    try {
      if (Platform.isIOS) {
        await _channel.invokeMethod<void>('play', 'chime_${chime.name}');
      } else {
        final player = await _player(chime);
        await player.seek(Duration.zero);
        await player.play();
      }
      return true;
    } catch (e) {
      appLogger.d('Chime: could not play ${chime.name}: $e');
      return false;
    }
  }

  Future<AudioPlayer> _player(Chime c) async {
    final existing = _players[c];
    if (existing != null) return existing;
    // Its own player that never takes the audio focus, so the session music
    // keeps playing under it.
    final p = AudioPlayer(
      handleInterruptions: false,
      androidApplyAudioAttributes: false,
      handleAudioSessionActivation: false,
    );
    await p.setAndroidAudioAttributes(const AndroidAudioAttributes(
      contentType: AndroidAudioContentType.sonification,
      usage: AndroidAudioUsage.notification,
    ));
    await p.setAsset(_asset(c));
    _players[c] = p;
    return p;
  }
}

/// Sounds & alerts settings for the More sheet.
class SoundPrefsNotifier extends StateNotifier<SoundPrefs> {
  SoundPrefsNotifier() : super(ChimeService.instance.prefs) {
    ChimeService.instance.load().then((p) {
      if (mounted) state = p;
    });
  }

  Future<void> setChimes(bool on) async {
    state = state.copyWith(chimes: on);
    await ChimeService.instance.save(state);
    // Prototype: turning chimes on plays one so you hear what it sounds like.
    if (on) await ChimeService.instance.play(Chime.ready, force: true);
  }

  Future<void> setPhoneAlerts(bool on) async {
    state = state.copyWith(phoneAlerts: on);
    await ChimeService.instance.save(state);
  }

  Future<void> setWeeklyCheck(bool on) async {
    state = state.copyWith(weeklyCheck: on);
    await ChimeService.instance.save(state);
  }
}

final soundPrefsProvider =
    StateNotifierProvider<SoundPrefsNotifier, SoundPrefs>(
  (ref) => SoundPrefsNotifier(),
);
