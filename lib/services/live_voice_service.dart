import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import 'package:record/record.dart';

class LiveVoiceService {
  LiveVoiceService({
    http.Client? client,
    AudioRecorder? recorder,
    AudioPlayer? player,
  }) : _client = client ?? http.Client(),
       _recorder = recorder ?? AudioRecorder(),
       _player = player ?? AudioPlayer();

  static const String _baseUrl = String.fromEnvironment(
    'TIVA_API_BASE_URL',
    defaultValue: '',
  );

  static const int _sampleRate = 16000;
  static const int _channels = 1;
  static const int _frameBytes = 640;
  static const int _uplinkHeaderBytes = 10;
  static const int _downlinkHeaderBytes = 13;

  final http.Client _client;
  final AudioRecorder _recorder;
  final AudioPlayer _player;

  WebSocket? _socket;
  StreamSubscription<dynamic>? _socketSubscription;
  StreamSubscription<Uint8List>? _microphoneSubscription;
  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<void>? _playerCompleteSubscription;
  StreamSubscription<PlayerState>? _playerStateSubscription;
  StreamSubscription<String>? _playerLogSubscription;

  final Map<String, BytesBuilder> _audioBuffers = {};
  final List<_VoiceSentence> _playQueue = [];
  final Map<int, int> _expectedSentences = {};
  final Map<int, int> _playedSentences = {};

  final StreamController<Map<String, dynamic>> _events =
      StreamController<Map<String, dynamic>>.broadcast();

  Stream<Map<String, dynamic>> get events => _events.stream;

  bool _connected = false;
  bool _muted = false;
  bool _disposed = false;
  bool _playing = false;
  bool _playbackPaused = false;
  bool _responseActive = false;
  bool _microphoneStarting = false;

  DateTime? _lastLevelEventAt;
  double _smoothedMicrophoneLevel = 0;
  double _estimatedNoiseRms = 120;
  Timer? _microphoneRestartTimer;
  int _microphoneChunkCount = 0;
  int _uplinkFrameCount = 0;
  bool _reportedSocketNotWritable = false;
  bool _reportedFirstPcmChunk = false;

  int _frameSequence = 0;
  int _activeResponseId = -1;
  int _activeSentenceIndex = -1;
  int _elapsedMs = 0;

  Stopwatch? _captureClock;
  Timer? _progressTimer;

  bool get isConnected => _connected;
  bool get isMuted => _muted;
  bool get isPlaying => _playing;
  bool get hasActiveResponse => _responseActive;
  bool get isResponsePaused => _playbackPaused;

  void _emit(String type, [Map<String, dynamic> data = const {}]) {
    if (_disposed || _events.isClosed) return;
    _events.add({...data, 'type': type});
  }

  Future<Map<String, dynamic>> _createSession() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw Exception('Please sign in to TIVA AI first.');
    }

    if (_baseUrl.isEmpty) {
      throw Exception('TIVA Cloud API address is not configured.');
    }

    final token = await user.getIdToken();
    if (token == null || token.isEmpty) {
      throw Exception('Could not obtain your authentication token.');
    }

    final uri = Uri.parse('$_baseUrl/v1/voice/session');

    final response = await _client.post(
      uri,
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
      body: jsonEncode({}),
    );

    final decoded = jsonDecode(response.body);

    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        decoded is! Map ||
        decoded['success'] != true ||
        decoded['ticket'] is! String ||
        decoded['websocketUrl'] is! String) {
      final message = decoded is Map && decoded['error'] is String
          ? decoded['error'] as String
          : 'Could not create a Live Voice session.';
      throw Exception(message);
    }

    return Map<String, dynamic>.from(decoded);
  }

  Future<void> connect() async {
    if (_disposed) throw StateError('Live Voice service is disposed.');
    if (_connected) return;

    _emit('connecting');

    try {
      final session = await _createSession();

      final websocketUrl = session['websocketUrl'] as String;
      final ticket = session['ticket'] as String;

      _socket = await WebSocket.connect(
        websocketUrl,
        headers: {'Authorization': 'Bearer $ticket'},
      );

      _socketSubscription = _socket!.listen(
        _handleSocketMessage,
        onError: (Object error) {
          _emit('error', {'message': 'Live Voice connection failed: $error'});
          _handleSocketClosed();
        },
        onDone: _handleSocketClosed,
        cancelOnError: false,
      );

      _connected = true;
      // Sequence numbers and capture timestamps are session-scoped. Do not
      // reset them when only the Android recorder is restarted.
      _frameSequence = 0;
      _reportedSocketNotWritable = false;
      _captureClock = Stopwatch()..start();

      await _player.setReleaseMode(ReleaseMode.stop);

      _playerCompleteSubscription ??=
          _player.onPlayerComplete.listen((_) {
        _handleSentenceCompleted();
      });

      _positionSubscription ??=
          _player.onPositionChanged.listen((position) {
        _elapsedMs = position.inMilliseconds;
      });

      _playerStateSubscription ??=
          _player.onPlayerStateChanged.listen((state) {
        debugPrint('TIVA audio player state: ${state.name}');
      });

      _playerLogSubscription ??= _player.onLog.listen(
        (message) {
          debugPrint('TIVA native audio log: $message');
        },
        onError: (Object error) {
          debugPrint('TIVA native audio log error: $error');
        },
      );
    } catch (error) {
      await disconnect();
      rethrow;
    }
  }

  Future<void> startMicrophone() async {
    if (!_connected) {
      throw StateError('Connect to Live Voice before starting the microphone.');
    }
    if (_muted) return;
    if (_microphoneSubscription != null || _microphoneStarting) return;

    _microphoneStarting = true;
    _microphoneRestartTimer?.cancel();

    try {
      final hasPermission = await _recorder.hasPermission();
      if (!hasPermission) {
        throw Exception('Microphone permission was not granted.');
      }

      // The recorder belongs exclusively to this service. Stop any stale
      // native recording session before opening a fresh PCM stream.
      try {
        await _recorder.stop();
      } catch (_) {}

      _pendingPcm.clear();
      _microphoneChunkCount = 0;
      _uplinkFrameCount = 0;
      _reportedFirstPcmChunk = false;

      final stream = await _recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: _sampleRate,
          numChannels: _channels,
          androidConfig: AndroidRecordConfig(
            audioSource: AndroidAudioSource.voiceRecognition,
          ),
        ),
      );

      _microphoneSubscription = stream.listen(
        _handleMicrophoneAudio,
        onError: (Object error, StackTrace stackTrace) {
          _emit('microphone.error', {
            'message': 'Android microphone stream failed: $error',
          });
          _scheduleMicrophoneRestart();
        },
        onDone: _handleMicrophoneStreamDone,
        cancelOnError: false,
      );

      _emit('microphone.started', {
        'sampleRate': _sampleRate,
        'channels': _channels,
        'format': 'pcm_s16le',
        'frameBytes': _frameBytes,
      });
    } catch (_) {
      _microphoneSubscription = null;
      _resetMicrophoneLevel();
      try {
        await _recorder.stop();
      } catch (_) {}
      rethrow;
    } finally {
      _microphoneStarting = false;
    }
  }

  final BytesBuilder _pendingPcm = BytesBuilder(copy: false);

  double _calculatePcmRms(Uint8List bytes) {
    final sampleCount = bytes.length ~/ 2;
    if (sampleCount == 0) return 0;

    final view = ByteData.sublistView(bytes, 0, sampleCount * 2);
    var energy = 0.0;
    for (var index = 0; index < sampleCount; index++) {
      final sample = view.getInt16(index * 2, Endian.little).toDouble();
      energy += sample * sample;
    }
    return math.sqrt(energy / sampleCount);
  }

  void _updateMicrophoneLevel(Uint8List chunk) {
    final rms = _calculatePcmRms(chunk);

    // Slowly track quiet room noise. A steady background hum therefore
    // becomes the floor instead of holding the orb permanently active.
    if (rms < math.max(900, _estimatedNoiseRms * 2.0)) {
      _estimatedNoiseRms = (_estimatedNoiseRms * 0.96) + (rms * 0.04);
    }

    final gate = math.max(180.0, _estimatedNoiseRms * 1.45);
    final target = rms <= gate
        ? 0.0
        : ((rms - gate) / 4200.0).clamp(0.0, 1.0).toDouble();

    // Fast attack and smooth release make speech visible without jitter.
    _smoothedMicrophoneLevel = target >= _smoothedMicrophoneLevel
        ? target
        : _smoothedMicrophoneLevel * 0.68;
    if (_smoothedMicrophoneLevel < 0.012) {
      _smoothedMicrophoneLevel = 0;
    }

    final now = DateTime.now();
    if (_lastLevelEventAt == null ||
        now.difference(_lastLevelEventAt!) >=
            const Duration(milliseconds: 100)) {
      _lastLevelEventAt = now;
      _emit('microphone.level', {
        'level': _smoothedMicrophoneLevel,
        'rms': rms.round(),
      });
    }
  }

  void _resetMicrophoneLevel() {
    _smoothedMicrophoneLevel = 0;
    _estimatedNoiseRms = 120;
    _lastLevelEventAt = null;
    _emit('microphone.level', {'level': 0.0, 'rms': 0});
  }

  void _handleMicrophoneStreamDone() {
    _microphoneSubscription = null;
    _resetMicrophoneLevel();
    _emit('microphone.stopped');
    _scheduleMicrophoneRestart();
  }

  void _scheduleMicrophoneRestart() {
    if (_disposed || !_connected || _muted || _microphoneStarting) return;
    _microphoneRestartTimer?.cancel();
    final previousSubscription = _microphoneSubscription;
    _microphoneSubscription = null;
    if (previousSubscription != null) {
      unawaited(previousSubscription.cancel());
    }
    unawaited(_recorder.stop());
    _pendingPcm.clear();
    _resetMicrophoneLevel();
    _microphoneRestartTimer = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(_startMicrophoneSafely()),
    );
  }

  void _handleMicrophoneAudio(Uint8List chunk) {
    if (!_connected || _muted || chunk.isEmpty) return;
    _microphoneChunkCount++;

    if (!_reportedFirstPcmChunk) {
      _reportedFirstPcmChunk = true;
      _emit('microphone.capture.active', {
        'firstChunkBytes': chunk.length,
        'sampleRate': _sampleRate,
        'channels': _channels,
        'rms': _calculatePcmRms(chunk).round(),
      });
    }

    _updateMicrophoneLevel(chunk);

    if (_socket == null || _socket!.readyState != WebSocket.open) {
      if (!_reportedSocketNotWritable) {
        _reportedSocketNotWritable = true;
        _emit('microphone.error', {
          'message': 'Microphone audio is captured but the voice connection is not writable.',
        });
      }
      return;
    }

    _pendingPcm.add(chunk);

    while (_pendingPcm.length >= _frameBytes) {
      final pending = _pendingPcm.takeBytes();
      final frame = Uint8List.fromList(pending.sublist(0, _frameBytes));
      final remaining = pending.sublist(_frameBytes);
      _pendingPcm.add(remaining);
      _sendUplinkFrame(frame);
    }
  }

  void _sendUplinkFrame(Uint8List pcm) {
    final socket = _socket;
    if (socket == null || !_connected || _muted) return;

    final frame = Uint8List(_uplinkHeaderBytes + pcm.length);
    final view = ByteData.sublistView(frame);

    view.setUint8(0, 1);
    view.setUint8(1, 0x01);
    view.setUint32(2, _frameSequence++, Endian.big);
    view.setUint32(6, _captureClock?.elapsedMilliseconds ?? 0, Endian.big);

    frame.setRange(_uplinkHeaderBytes, frame.length, pcm);

    try {
      socket.add(frame);
      _uplinkFrameCount++;
      if (_uplinkFrameCount % 50 == 0) {
        _emit('microphone.uplink.sent', {
          'chunks': _microphoneChunkCount,
          'framesSent': _uplinkFrameCount,
          'captureMs': _captureClock?.elapsedMilliseconds ?? 0,
        });
      }
    } catch (error) {
      _emit('microphone.error', {
        'message': 'Could not transmit microphone audio: $error',
      });
      _scheduleMicrophoneRestart();
    }
  }

  void _handleSocketMessage(dynamic message) {
    if (message is String) {
      _handleControlEvent(message);
    } else if (message is Uint8List) {
      _handleDownlinkAudio(message);
    } else if (message is List<int>) {
      _handleDownlinkAudio(Uint8List.fromList(message));
    } else if (message is ByteBuffer) {
      _handleDownlinkAudio(message.asUint8List());
    }
  }

  void _handleControlEvent(String message) {
    try {
      final decoded = jsonDecode(message);
      if (decoded is! Map) return;

      final event = Map<String, dynamic>.from(decoded);
      final type = event['type'] as String?;

      if (type == null) return;

      if (type == 'response.started') {
        final id = event['responseId'];
        if (id is int) {
          _activeResponseId = id;
          _playedSentences[id] = 0;
          _responseActive = true;
        }
      }

      if (type == 'response.completed') {
        // Keep the response active until its audio has actually finished.
      }

      if (type == 'response.finished') {
        final id = event['responseId'];
        final count = event['sentences'];

        if (id is int && count is int) {
          _expectedSentences[id] = count;
          _tryFinishResponse(id);
        }
      }

      if (type == 'response.error') {
        final id = event['responseId'];
        if (id is! int || id == _activeResponseId) {
          _responseActive = false;
        }
      }

      if (type == 'response.cancelled') {
        final id = event['responseId'];
        if (id is! int || id == _activeResponseId) {
          _responseActive = false;
        }
        unawaited(_stopPlaybackForInterruption(sendProgress: false));
      }

      if (type == 'playback.pause') {
        unawaited(_pausePlaybackForInterruption());
        return;
      }

      if (type == 'playback.resume') {
        unawaited(_resumePlaybackAfterInterruption());
        return;
      }

      if (type == 'session.ready') {
        // Android speech_to_text owns Live Voice input.
        // Keep this WebSocket for server responses and Edge TTS playback.
        _emit('ready', event);
        return;
      }

      _emit(type, event);
    } catch (error) {
      _emit('error', {'message': 'Invalid Live Voice event: $error'});
    }
  }

  void _handleDownlinkAudio(Uint8List bytes) {
    if (bytes.length < _downlinkHeaderBytes) return;

    final view = ByteData.sublistView(bytes);

    if (view.getUint8(0) != 1 || view.getUint8(1) != 0x81) {
      return;
    }

    final responseId = view.getUint32(2, Endian.big);
    final sentenceIndex = view.getUint16(6, Endian.big);
    final chunkSeq = view.getUint32(8, Endian.big);
    final flags = view.getUint8(12);

    final payload = bytes.sublist(_downlinkHeaderBytes);

    debugPrint(
      'TIVA DOWNLINK: response=$responseId sentence=$sentenceIndex '
      'chunk=$chunkSeq flags=$flags frameBytes=${bytes.length} '
      'payloadBytes=${payload.length}',
    );
    final key = '$responseId:$sentenceIndex';

    final buffer = _audioBuffers.putIfAbsent(
      key,
      () => BytesBuilder(copy: false),
    );

    buffer.add(payload);

    final sentenceFinal = (flags & 1) != 0;

    if (!sentenceFinal) return;

    final audio = buffer.takeBytes();
    _audioBuffers.remove(key);

    final preview = audio
        .take(8)
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join(' ');

    debugPrint(
      'TIVA AUDIO ASSEMBLED: response=$responseId '
      'sentence=$sentenceIndex bytes=${audio.length} '
      'firstBytes=[$preview]',
    );

    if (audio.isEmpty) return;

    _playQueue.add(
      _VoiceSentence(
        responseId: responseId,
        sentenceIndex: sentenceIndex,
        audio: audio,
      ),
    );

    _playQueue.sort((a, b) {
      final responseOrder = a.responseId.compareTo(b.responseId);
      if (responseOrder != 0) return responseOrder;
      return a.sentenceIndex.compareTo(b.sentenceIndex);
    });

    _emit('audio.received', {
      'responseId': responseId,
      'sentenceIndex': sentenceIndex,
    });

    unawaited(_playNextSentence());
  }

  Future<void> _playNextSentence() async {
    if (_playing || _playbackPaused || _playQueue.isEmpty || !_connected)
      return;

    final sentence = _playQueue.removeAt(0);

    _playing = true;
    _activeResponseId = sentence.responseId;
    _activeSentenceIndex = sentence.sentenceIndex;
    _elapsedMs = 0;

    try {
      final preview = sentence.audio
          .take(8)
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join(' ');

      debugPrint(
        'TIVA PLAY REQUEST: response=${sentence.responseId} '
        'sentence=${sentence.sentenceIndex} '
        'bytes=${sentence.audio.length} '
        'firstBytes=[$preview]',
      );

      await _player.play(
        BytesSource(
          sentence.audio,
          mimeType: 'audio/mpeg',
        ),
      );

      debugPrint(
        'TIVA PLAY COMMAND RETURNED: '
        'playerState=${_player.state.name}',
      );

      _emit('audio.playing', {
        'responseId': sentence.responseId,
        'sentenceIndex': sentence.sentenceIndex,
      });

      _progressTimer?.cancel();
      _progressTimer = Timer.periodic(
        const Duration(milliseconds: 250),
        (_) => _sendPlaybackProgress(),
      );
    } catch (error, stackTrace) {
      _playing = false;
      debugPrint('TIVA audio playback failed: $error');
      debugPrintStack(stackTrace: stackTrace);
      _emit('error', {'message': 'Could not play TIVA audio: $error'});
      unawaited(_playNextSentence());
    }
  }

  void _sendPlaybackProgress() {
    if (!_playing || !_connected) return;

    _sendControl({
      'type': 'playback.progress',
      'responseId': _activeResponseId,
      'sentenceIndex': _activeSentenceIndex,
      'elapsedMs': _elapsedMs,
    });
  }

  void _handleSentenceCompleted() {
    if (!_playing) return;

    _progressTimer?.cancel();
    _sendPlaybackProgress();

    final responseId = _activeResponseId;
    _playedSentences[responseId] = (_playedSentences[responseId] ?? 0) + 1;

    _playing = false;
    _emit('audio.completed', {'responseId': responseId});
    _tryFinishResponse(responseId);
    unawaited(_playNextSentence());
  }

  void _tryFinishResponse(int responseId) {
    final expected = _expectedSentences[responseId];
    final played = _playedSentences[responseId] ?? 0;

    if (expected == null || played < expected) return;

    final hasQueuedAudio = _playQueue.any(
      (item) => item.responseId == responseId,
    );

    if (hasQueuedAudio || (_playing && _activeResponseId == responseId)) {
      return;
    }

    _sendControl({'type': 'playback.finished', 'responseId': responseId});

    _expectedSentences.remove(responseId);
    _playedSentences.remove(responseId);

    if (responseId == _activeResponseId) {
      _responseActive = false;
      _emit('response.playback_completed', {'responseId': responseId});
    }
  }

  Future<void> _startMicrophoneSafely() async {
    try {
      await startMicrophone();
    } catch (error) {
      _resetMicrophoneLevel();
      _emit('microphone.error', {
        'message': 'Could not start the Live Voice microphone: $error',
      });
    }
  }

  Future<void> _pausePlaybackForInterruption() async {
    if (!_connected || _playbackPaused) return;

    _playbackPaused = true;
    _progressTimer?.cancel();

    if (_playing) {
      try {
        await _player.pause();
      } catch (error) {
        _playbackPaused = false;
        _emit('error', {'message': 'Could not pause TIVA audio: $error'});
        return;
      }

      try {
        final position = await _player.getCurrentPosition();
        if (position != null) {
          _elapsedMs = position.inMilliseconds;
        }
      } catch (_) {}

      _sendPlaybackProgress();
    }

    _sendControl({
      'type': 'playback.pause.ack',
      'responseId': _activeResponseId,
      // -1 means no sentence is currently playing.
      'sentenceIndex': _playing ? _activeSentenceIndex : -1,
      'elapsedMs': _playing ? _elapsedMs : 0,
    });

    _emit('playback.paused');
  }

  Future<void> _resumePlaybackAfterInterruption() async {
    if (!_connected || !_playbackPaused) return;

    _playbackPaused = false;

    try {
      if (_playing) {
        await _player.resume();

        _progressTimer?.cancel();
        _progressTimer = Timer.periodic(
          const Duration(milliseconds: 250),
          (_) => _sendPlaybackProgress(),
        );
      } else {
        unawaited(_playNextSentence());
      }

      _emit('playback.resumed');
    } catch (error) {
      _emit('error', {'message': 'Could not resume TIVA audio: $error'});
    }
  }

  Future<void> _stopPlaybackForInterruption({bool sendProgress = true}) async {
    _playbackPaused = false;
    _progressTimer?.cancel();

    if (_playing && sendProgress) {
      _sendPlaybackProgress();
    }

    _playQueue.clear();
    _audioBuffers.clear();

    await _player.stop();

    _playing = false;
    _emit('playback.interrupted');
  }

  bool _sendControl(Map<String, dynamic> message) {
    final socket = _socket;

    if (socket == null || !_connected || socket.readyState != WebSocket.open) {
      return false;
    }

    try {
      socket.add(jsonEncode(message));
      return true;
    } catch (error) {
      _emit('error', {
        'message': 'Could not send a Live Voice control event: $error',
      });
      return false;
    }
  }

  void _handleSocketClosed() {
    if (!_connected) return;
    _connected = false;
    _microphoneRestartTimer?.cancel();
    _microphoneRestartTimer = null;
    final subscription = _microphoneSubscription;
    _microphoneSubscription = null;
    if (subscription != null) unawaited(subscription.cancel());
    unawaited(_recorder.stop());
    _pendingPcm.clear();
    _resetMicrophoneLevel();
    unawaited(_stopPlaybackForInterruption(sendProgress: false));
    _emit('disconnected');
  }

  Future<void> setMuted(bool muted) async {
    if (_muted == muted) return;

    _muted = muted;

    // Android speech_to_text is controlled by VoiceScreen.
    // The server mute control remains available for session state.
    if (_connected) {
      _sendControl({'type': 'mute', 'muted': muted});
    }

    _emit('mute.changed', {'muted': muted});
  }

  void notifySpeechStarted() {
    if (!_connected || _muted) return;
    _sendControl({'type': 'speech.started'});
  }

  Future<void> submitTranscript(String text) async {
    final clean = text.trim();
    if (clean.isEmpty) return;

    if (!_connected) {
      throw StateError('TIVA Live Voice is not connected.');
    }

    if (_muted) {
      throw StateError('TIVA Live Voice is muted.');
    }

    final sent = _sendControl({'type': 'transcript.submit', 'text': clean});

    if (!sent) {
      throw StateError(
        'The Live Voice connection could not accept your transcript.',
      );
    }
  }

  Future<void> disconnect() async {
    _microphoneRestartTimer?.cancel();
    _microphoneRestartTimer = null;
    _progressTimer?.cancel();
    _progressTimer = null;

    try {
      await _microphoneSubscription?.cancel();
    } catch (_) {}
    _microphoneSubscription = null;

    try {
      await _recorder.stop();
    } catch (_) {}

    try {
      await _stopPlaybackForInterruption();
    } catch (_) {
      _playing = false;
    }

    _sendControl({'type': 'session.end'});

    try {
      await _socketSubscription?.cancel();
    } catch (_) {}
    _socketSubscription = null;

    try {
      await _socket?.close();
    } catch (_) {}
    _socket = null;

    _connected = false;
    _muted = false;
    _playbackPaused = false;
    _pendingPcm.clear();
    _resetMicrophoneLevel();
    _audioBuffers.clear();
    _playQueue.clear();
    _expectedSentences.clear();
    _playedSentences.clear();
    _captureClock?.stop();
    _captureClock = null;
    _frameSequence = 0;
    _reportedSocketNotWritable = false;

    _emit('disconnected');
  }

  Future<void> dispose() async {
    if (_disposed) return;

    await disconnect();

    try {
      await _positionSubscription?.cancel();
    } catch (_) {}
    _positionSubscription = null;

    try {
      await _playerCompleteSubscription?.cancel();
    } catch (_) {}
    _playerCompleteSubscription = null;

    try {
      await _playerStateSubscription?.cancel();
    } catch (_) {}
    _playerStateSubscription = null;

    try {
      await _playerLogSubscription?.cancel();
    } catch (_) {}
    _playerLogSubscription = null;

    try {
      await _recorder.dispose();
    } catch (_) {}

    try {
      await _player.dispose();
    } catch (_) {}

    _client.close();
    _disposed = true;

    await _events.close();
  }
}

class _VoiceSentence {
  const _VoiceSentence({
    required this.responseId,
    required this.sentenceIndex,
    required this.audio,
  });

  final int responseId;
  final int sentenceIndex;
  final Uint8List audio;
}
