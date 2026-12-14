import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import 'package:record/record.dart';

class LiveVoiceService {
  LiveVoiceService({
    http.Client? client,
    AudioRecorder? recorder,
    AudioPlayer? player,
  })  : _client = client ?? http.Client(),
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

  int _frameSequence = 0;
  int _activeResponseId = -1;
  int _latestResponseId = -1;
  final Set<int> _cancelledResponseIds = <int>{};
  int _activeSentenceIndex = -1;
  int _elapsedMs = 0;
  int _playbackGeneration = 0;
  Future<void> _playerStopFuture = Future<void>.value();

  double _microphoneNoiseFloor = 120;
  int _speechFrames = 0;
  bool _localBargeInActive = false;

  Stopwatch? _captureClock;
  Timer? _progressTimer;

  bool get isConnected => _connected;
  bool get isMuted => _muted;
  bool get isPlaying => _playing;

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
          _connected = false;
        },
        onDone: () {
          _connected = false;
          _emit('disconnected');
        },
        cancelOnError: false,
      );

      _connected = true;

      await _player.setReleaseMode(ReleaseMode.stop);

      _playerCompleteSubscription =
          _player.onPlayerComplete.listen((_) {
        _handleSentenceCompleted();
      });

      _positionSubscription = _player.onPositionChanged.listen((position) {
        _elapsedMs = position.inMilliseconds;
      });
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

    if (!await _recorder.hasPermission()) {
      throw Exception('Microphone permission was not granted.');
    }

    await _microphoneSubscription?.cancel();

    final stream = await _recorder.startStream(
      const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: _sampleRate,
        numChannels: _channels,
        echoCancel: true,
        noiseSuppress: true,
      ),
    );

    _captureClock = Stopwatch()..start();

    _microphoneSubscription = stream.listen(
      _handleMicrophoneAudio,
      onError: (Object error) {
        _emit('error', {'message': 'Microphone error: $error'});
      },
    );

    _emit('microphone.started');
  }

  final BytesBuilder _pendingPcm = BytesBuilder(copy: false);

  void _handleMicrophoneAudio(Uint8List chunk) {
    if (!_connected || _muted || _socket == null) return;

    _pendingPcm.add(chunk);

    while (_pendingPcm.length >= _frameBytes) {
      final pending = _pendingPcm.takeBytes();
      final frame = Uint8List.fromList(pending.sublist(0, _frameBytes));
      final remaining = pending.sublist(_frameBytes);

      _pendingPcm.add(remaining);

      _detectLocalBargeIn(frame);
      _sendUplinkFrame(frame);
    }
  }

  void _detectLocalBargeIn(Uint8List pcm) {
    if (!_playing || _localBargeInActive || pcm.length < 2) {
      if (!_playing) {
        _speechFrames = 0;
      }
      return;
    }

    final data = ByteData.sublistView(pcm);
    var sumSquares = 0.0;
    final samples = pcm.length ~/ 2;

    for (var i = 0; i < samples; i++) {
      final sample = data.getInt16(i * 2, Endian.little);
      sumSquares += sample * sample;
    }

    final rms = math.sqrt(sumSquares / samples);

    final threshold = _microphoneNoiseFloor * 3.5 > 900
        ? _microphoneNoiseFloor * 3.5
        : 900.0;

    if (rms >= threshold) {
      _speechFrames++;
    } else {
      _speechFrames = 0;

      // Adapt the baseline only from quieter frames.
      _microphoneNoiseFloor =
          (_microphoneNoiseFloor * 0.95) + (rms * 0.05);
    }

    if (_speechFrames >= 4) {
      _triggerLocalBargeIn();
    }
  }

  void _triggerLocalBargeIn() {
    if (!_playing || _localBargeInActive) return;

    _localBargeInActive = true;
    _speechFrames = 0;

    final interruptedResponseId = _activeResponseId;
    if (interruptedResponseId >= 0) {
      _cancelledResponseIds.add(interruptedResponseId);
      _expectedSentences.remove(interruptedResponseId);
      _playedSentences.remove(interruptedResponseId);
    }

    final played = _activeResponseId >= 0 && _activeSentenceIndex >= 0
        ? {
            'sentence_idx': _activeSentenceIndex,
            'sentence_played_ms': _elapsedMs,
          }
        : null;

    // Stop local playback immediately, before waiting for the server.
    _playing = false;
    _playbackGeneration++;
    _progressTimer?.cancel();
    _progressTimer = null;

    _playQueue.clear();
    _audioBuffers.clear();

    _playerStopFuture = _stopPlayerSafely();

    _sendControl({
      'type': 'barge_in',
      if (played != null) 'played': played,
    });

    _emit('playback.interrupted');
  }

  void _sendUplinkFrame(Uint8List pcm) {
    final socket = _socket;
    if (socket == null || !_connected || _muted) return;

    final frame = Uint8List(_uplinkHeaderBytes + pcm.length);
    final view = ByteData.sublistView(frame);

    view.setUint8(0, 1);
    view.setUint8(1, 0x01);
    view.setUint32(2, _frameSequence++, Endian.big);
    view.setUint32(
      6,
      _captureClock?.elapsedMilliseconds ?? 0,
      Endian.big,
    );

    frame.setRange(_uplinkHeaderBytes, frame.length, pcm);

    socket.add(frame);
  }

  void _handleSocketMessage(dynamic message) {
    if (message is String) {
      _handleControlEvent(message);
    } else if (message is List<int>) {
      _handleDownlinkAudio(Uint8List.fromList(message));
    } else if (message is Uint8List) {
      _handleDownlinkAudio(message);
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
        if (id is int && id > _latestResponseId) {
          _latestResponseId = id;
          _playedSentences[id] = 0;
          _localBargeInActive = false;
          _speechFrames = 0;
        }
      }

      if (type == 'response.finished') {
        final id = event['responseId'];
        final count = event['sentences'];

        if (id is int &&
            count is int &&
            id == _latestResponseId &&
            !_cancelledResponseIds.contains(id)) {
          _expectedSentences[id] = count;
          _tryFinishResponse(id);
        }
      }

      if (type == 'response.cancelled') {
        final id = event['responseId'];
        if (id is int) {
          _cancelledResponseIds.add(id);
          _expectedSentences.remove(id);
          _playedSentences.remove(id);
          _audioBuffers.removeWhere(
            (key, value) => key.startsWith('$id:'),
          );
          _playQueue.removeWhere(
            (sentence) => sentence.responseId == id,
          );
        }
        if (_playing && _activeResponseId == id) {
          unawaited(
            _stopPlaybackForInterruption(
              sendProgress: false,
              responseId: id,
            ),
          );
        }
      }

      if (type == 'session.ready') {
        _emit('ready', event);
        unawaited(_startMicrophoneSafely());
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
    final flags = view.getUint8(12);

    // Reject late audio from cancelled or superseded responses.
    if (responseId != _latestResponseId ||
        _cancelledResponseIds.contains(responseId)) {
      return;
    }

    final payload = bytes.sublist(_downlinkHeaderBytes);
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
    if (_playing ||
        _playQueue.isEmpty ||
        !_connected ||
        _muted ||
        _localBargeInActive) {
      return;
    }

    final playbackGeneration = _playbackGeneration;

    // Never start new audio while an earlier player stop is pending.
    await _playerStopFuture;

    if (playbackGeneration != _playbackGeneration ||
        _playing ||
        !_connected ||
        _muted ||
        _localBargeInActive) {
      return;
    }

    // Discard stale queue entries before starting playback.
    _playQueue.removeWhere(
      (item) =>
          item.responseId != _latestResponseId ||
          _cancelledResponseIds.contains(item.responseId),
    );

    if (_playQueue.isEmpty) return;

    final sentence = _playQueue.removeAt(0);

    _playing = true;
    _activeResponseId = sentence.responseId;
    _activeSentenceIndex = sentence.sentenceIndex;
    _elapsedMs = 0;

    _emit('audio.playing', {
      'responseId': sentence.responseId,
      'sentenceIndex': sentence.sentenceIndex,
    });

    try {
      await _player.play(BytesSource(sentence.audio));

      if (playbackGeneration != _playbackGeneration ||
          sentence.responseId != _latestResponseId ||
          _cancelledResponseIds.contains(sentence.responseId)) {
        return;
      }

      _progressTimer?.cancel();
      _progressTimer = Timer.periodic(
        const Duration(milliseconds: 250),
        (_) => _sendPlaybackProgress(),
      );
    } catch (error) {
      if (playbackGeneration == _playbackGeneration) {
        _playing = false;
        _emit('error', {'message': 'Could not play TIVA audio: $error'});
        unawaited(_playNextSentence());
      }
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

    _playedSentences[responseId] =
        (_playedSentences[responseId] ?? 0) + 1;

    _playing = false;
    _emit('audio.completed', {'responseId': responseId});

    _tryFinishResponse(responseId);
    unawaited(_playNextSentence());
  }

  void _tryFinishResponse(int responseId) {
    if (responseId != _latestResponseId ||
        _cancelledResponseIds.contains(responseId)) {
      return;
    }

    final expected = _expectedSentences[responseId];
    final played = _playedSentences[responseId] ?? 0;

    if (expected == null || played < expected) return;

    final hasQueuedAudio =
        _playQueue.any((item) => item.responseId == responseId);

    if (hasQueuedAudio ||
        (_playing && _activeResponseId == responseId)) {
      return;
    }

    _sendControl({
      'type': 'playback.finished',
      'responseId': responseId,
    });

    _expectedSentences.remove(responseId);
    _playedSentences.remove(responseId);
  }

  Future<void> _startMicrophoneSafely() async {
    try {
      await startMicrophone();
    } catch (error) {
      _emit('error', {
        'message': 'Could not start the Live Voice microphone: $error',
      });
    }
  }

  Future<void> _stopPlaybackForInterruption({
    bool sendProgress = true,
    int? responseId,
  }) async {
    // A delayed cancellation must never stop a newer response.
    if (responseId != null &&
        (!_playing || _activeResponseId != responseId)) {
      return;
    }

    if (responseId == null || _activeResponseId == responseId) {
      _progressTimer?.cancel();
      _progressTimer = null;

      if (_playing && sendProgress) {
        _sendPlaybackProgress();
      }

      _playing = false;
      _playbackGeneration++;
    }

    if (responseId == null) {
      _playQueue.clear();
      _audioBuffers.clear();
    } else {
      _playQueue.removeWhere(
        (item) => item.responseId == responseId,
      );
      _audioBuffers.removeWhere(
        (key, value) => key.startsWith('$responseId:'),
      );
    }

    _playerStopFuture = _stopPlayerSafely();
    await _playerStopFuture;

    _emit('playback.interrupted');
  }

  Future<void> _stopPlayerSafely() async {
    try {
      await _player.stop();
    } catch (error) {
      _emit('error', {
        'message': 'Could not stop interrupted TIVA audio: $error',
      });
    }
  }

  void _sendControl(Map<String, dynamic> message) {
    final socket = _socket;
    if (socket == null || !_connected) return;

    socket.add(jsonEncode(message));
  }

  Future<void> setMuted(bool muted) async {
    if (!_connected || _muted == muted) return;

    _muted = muted;

    if (muted) {
      await _microphoneSubscription?.cancel();
      _microphoneSubscription = null;
      await _recorder.stop();
      _pendingPcm.clear();
    } else {
      await startMicrophone();
    }

    _sendControl({'type': 'mute', 'muted': muted});
    _emit('mute.changed', {'muted': muted});
  }

  Future<void> disconnect() async {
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
    _pendingPcm.clear();
    _audioBuffers.clear();
    _playQueue.clear();
    _expectedSentences.clear();
    _playedSentences.clear();
    _cancelledResponseIds.clear();
    _latestResponseId = -1;
    _activeResponseId = -1;
    _playbackGeneration++;
    _speechFrames = 0;
    _localBargeInActive = false;
    _microphoneNoiseFloor = 120;
    _captureClock?.stop();
    _captureClock = null;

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
