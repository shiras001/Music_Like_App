import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:video_player/video_player.dart';

import '../domain/entities.dart';

final currentVideoPlayerControllerProvider =
    StateProvider<VideoPlayerController?>((ref) => null);

class VideoPlaybackCoordinator {
  final AudioPlayer _audioPlayer;
  final void Function(VideoPlayerController?) _onControllerChanged;

  VideoPlayerController? _controller;
  String? _songId;
  String? _pendingSongId;
  Future<void>? _pendingUpdate;
  int _generation = 0;
  bool _isSeeking = false;

  VideoPlaybackCoordinator(
    this._audioPlayer,
    this._onControllerChanged,
  );

  Future<void> updateSong(Song? song) {
    final songId = song?.id;
    final pending = _pendingUpdate;
    if (pending != null && _pendingSongId == songId) return pending;

    final operation = _updateSong(song);
    _pendingSongId = songId;
    _pendingUpdate = operation;
    return operation.whenComplete(() {
      if (identical(_pendingUpdate, operation)) {
        _pendingSongId = null;
        _pendingUpdate = null;
      }
    });
  }

  Future<void> _updateSong(Song? song) async {
    final generation = ++_generation;
    if (song == null || !song.isVideo || song.localPath == null) {
      await _releaseController();
      if (generation == _generation) {
        await _setAudioVolume(1);
      }
      return;
    }

    // 音声はjust_audioから出力し、VideoPlayerは映像表示に限定する。
    final audioReady = await _setAudioVolume(1);
    if (generation != _generation) return;
    if (!audioReady) {
      await _releaseController();
      return;
    }

    final current = _controller;
    if (_songId == song.id && current?.value.isInitialized == true) {
      await _syncPosition(_audioPlayer.position, force: true);
      await syncPlayback(_audioPlayer.playing);
      return;
    }

    await _releaseController();
    if (generation != _generation) return;

    final controller = VideoPlayerController.file(
      File(song.localPath!),
      videoPlayerOptions: VideoPlayerOptions(
        allowBackgroundPlayback: false,
        mixWithOthers: false,
      ),
    );

    try {
      await controller.initialize();
      if (generation != _generation) {
        await controller.dispose();
        return;
      }

      await controller.setVolume(0);
      await controller.setPlaybackSpeed(_audioPlayer.speed);
      await controller.setLooping(_audioPlayer.loopMode == LoopMode.one);
      await controller
          .seekTo(_boundedPosition(_audioPlayer.position, controller));

      _controller = controller;
      _songId = song.id;
      _onControllerChanged(controller);
      await syncPlayback(_audioPlayer.playing);
    } catch (error) {
      try {
        await controller.dispose();
      } catch (disposeError) {
        debugPrint('[VideoPlayback] controller disposal failed: $disposeError');
      }

      if (generation == _generation) {
        _controller = null;
        _songId = null;
        _onControllerChanged(null);
        await _setAudioVolume(1);
      }
      debugPrint(
          '[VideoPlayback] failed to initialize ${song.localPath}: $error');
    }
  }

  Future<void> prepareAudioForVideoSource(Song? song) async {
    if (song != null && song.isVideo && song.localPath != null) {
      await _setAudioVolume(1);
    }
  }

  void syncPosition(Duration position) {
    unawaited(_syncPosition(position));
  }

  Future<void> _syncPosition(Duration position, {bool force = false}) async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized || _isSeeking) {
      return;
    }

    final currentMs = controller.value.position.inMilliseconds;
    final target = _boundedPosition(position, controller);
    if (!force && (currentMs - target.inMilliseconds).abs() < 450) return;

    _isSeeking = true;
    try {
      await controller.seekTo(target);
    } catch (error) {
      debugPrint('[VideoPlayback] position sync failed: $error');
    } finally {
      _isSeeking = false;
    }
  }

  Duration _boundedPosition(
    Duration position,
    VideoPlayerController controller,
  ) {
    final duration = controller.value.duration;
    if (position.isNegative) return Duration.zero;
    return duration > Duration.zero && position > duration
        ? duration
        : position;
  }

  Future<void> syncPlayback(bool isPlaying) async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;

    try {
      if (isPlaying && !controller.value.isPlaying) {
        await controller.play();
      } else if (!isPlaying && controller.value.isPlaying) {
        await controller.pause();
      }
    } catch (error) {
      debugPrint('[VideoPlayback] playback sync failed: $error');
    }
  }

  Future<void> setSpeed(double speed) async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    try {
      await controller.setPlaybackSpeed(speed);
    } catch (error) {
      debugPrint('[VideoPlayback] speed sync failed: $error');
    }
  }

  Future<void> setLooping(bool looping) async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    try {
      await controller.setLooping(looping);
    } catch (error) {
      debugPrint('[VideoPlayback] loop sync failed: $error');
    }
  }

  Future<bool> _setAudioVolume(double volume) async {
    try {
      await _audioPlayer.setVolume(volume);
      return true;
    } catch (error) {
      debugPrint('[VideoPlayback] audio volume update failed: $error');
      return false;
    }
  }

  Future<void> _releaseController() async {
    final controller = _controller;
    _controller = null;
    _songId = null;
    _onControllerChanged(null);
    if (controller == null) return;

    try {
      await controller.pause();
    } catch (error) {
      debugPrint('[VideoPlayback] pause before disposal failed: $error');
    }
    try {
      await controller.dispose();
    } catch (error) {
      debugPrint('[VideoPlayback] controller disposal failed: $error');
    }
  }

  Future<void> dispose() async {
    _generation++;
    _pendingSongId = null;
    _pendingUpdate = null;
    await _releaseController();
  }
}
