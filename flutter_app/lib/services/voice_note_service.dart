import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as base_http;
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../api_config.dart';
import 'connect_crypto.dart';
import 'secure_http.dart' as http;   // the pinned client, as everywhere else

/// Voice notes for Connect chats.
///
/// The recording never exists anywhere we could read it: it is captured to a
/// temp file, encrypted with the same X25519/ChaCha20 key as the text in the
/// conversation, and the ciphertext is what gets uploaded. The plaintext temp
/// file is deleted as soon as it has been sealed.
///
/// Playback has to go the other way — an audio player needs a real file — so a
/// decrypted copy exists on disk while it plays and is deleted afterwards. It
/// lives in the app's cache directory, which is private to the app and cleared
/// by the OS under storage pressure.
class VoiceNoteService {
  VoiceNoteService._();

  /// Both the recorder's ceiling and the server's. A minute is long for a
  /// voice note, and every second is bytes in a bucket that has to be paid
  /// for and bandwidth on someone else's phone plan.
  static const maxSeconds = 60;

  /// 32 kbps mono AAC: about 240 KB for a full minute, and speech at this
  /// bitrate is entirely intelligible. Music would not be, which is a fair
  /// trade for a feature meant for talking.
  static const _bitRate = 32000;
  static const _sampleRate = 22050;

  static final AudioRecorder _recorder = AudioRecorder();
  static String? _activePath;

  static Future<bool> hasPermission() => _recorder.hasPermission();

  /// Begin recording. Returns false if the microphone was refused.
  static Future<bool> start() async {
    if (!await _recorder.hasPermission()) return false;
    final dir = await getTemporaryDirectory();
    final path =
        '${dir.path}/vn_${DateTime.now().millisecondsSinceEpoch}.m4a';
    await _recorder.start(
      const RecordConfig(
        encoder: AudioEncoder.aacLc,
        bitRate: _bitRate,
        sampleRate: _sampleRate,
        numChannels: 1,
      ),
      path: path,
    );
    _activePath = path;
    return true;
  }

  /// Stop and throw the recording away — a cancelled press must leave nothing
  /// behind, on disk or anywhere else.
  static Future<void> cancel() async {
    try {
      await _recorder.stop();
    } catch (_) {}
    await _shred(_activePath);
    _activePath = null;
  }

  static Future<bool> get isRecording => _recorder.isRecording();

  /// Stop, seal, and upload. Returns the stored object's path, or null.
  ///
  /// The plaintext file is deleted whatever happens — including when the
  /// upload fails, when encryption is refused, and when the recording turns
  /// out to be too short to be worth sending.
  static Future<VoiceUpload?> stopAndUpload({
    required String peerPublicKey,
    required String senderEmail,
    required int matchId,
    required int seconds,
  }) async {
    String? path;
    try {
      path = await _recorder.stop();
      if (path == null) return null;
      final file = File(path);
      if (!await file.exists()) return null;
      final raw = await file.readAsBytes();
      if (raw.isEmpty) return null;

      // Sealed before it touches the network. A null here means there is no
      // key for this person — and unlike a text message, which falls back to
      // plaintext, a recording of someone's voice is never sent in the clear.
      final sealed = await ConnectCrypto.encryptBytes(peerPublicKey, raw);
      if (sealed == null) return null;

      final url = await _upload(sealed, senderEmail, matchId);
      if (url == null) return null;
      return VoiceUpload(url: url, seconds: seconds.clamp(1, maxSeconds));
    } catch (e) {
      debugPrint('voice note failed: $e');
      return null;
    } finally {
      await _shred(path ?? _activePath);
      _activePath = null;
    }
  }

  static Future<String?> _upload(
      Uint8List sealed, String senderEmail, int matchId) async {
    final req = base_http.MultipartRequest(
        'POST', Uri.parse('${ApiConfig.baseUrl}/api/connect/voice'))
      ..fields['sender_email'] = senderEmail
      ..fields['match_id'] = '$matchId'
      ..files.add(base_http.MultipartFile.fromBytes('file', sealed,
          filename: 'note.bin'));
    // Through the pinned client, not req.send(): a bare send() builds its own
    // client, which would skip both the pin and the session token.
    final streamed = await http.pinnedClient.send(req);
    if (streamed.statusCode != 200) return null;
    final body = await streamed.stream.bytesToString();
    final match = RegExp(r'"audio_url"\s*:\s*"([^"]+)"').firstMatch(body);
    return match?.group(1);
  }

  /// Fetch, decrypt, and write a playable temp file. Null when it cannot be
  /// opened on this device — a different phone recorded it, or the key moved.
  static Future<File?> fetchDecrypted({
    required String audioUrl,
    required String? peerPublicKey,
  }) async {
    try {
      final resolved = ApiConfig.mediaUrl(audioUrl);
      if (resolved == null) return null;
      final res = await http.pinnedClient.get(Uri.parse(resolved));
      if (res.statusCode != 200) return null;
      final clear =
          await ConnectCrypto.decryptBytes(peerPublicKey, res.bodyBytes);
      if (clear == null) return null;
      final dir = await getTemporaryDirectory();
      final out = File('${dir.path}/vn_play_${audioUrl.hashCode}.m4a');
      await out.writeAsBytes(clear, flush: true);
      return out;
    } catch (e) {
      debugPrint('voice playback failed: $e');
      return null;
    }
  }

  /// Delete every decrypted clip this session left behind.
  ///
  /// Called when a chat closes. Without it, leaving a conversation would
  /// leave readable copies of an encrypted recording sitting in the cache.
  static Future<void> clearPlaybackCache() async {
    try {
      final dir = await getTemporaryDirectory();
      await for (final f in dir.list()) {
        if (f is File && f.path.contains('/vn_play_')) {
          await f.delete().catchError((_) => f);
        }
      }
    } catch (_) {}
  }

  static Future<void> _shred(String? path) async {
    if (path == null) return;
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  static Future<void> dispose() async {
    try {
      await _recorder.dispose();
    } catch (_) {}
  }
}

class VoiceUpload {
  final String url;
  final int seconds;
  const VoiceUpload({required this.url, required this.seconds});
}

/// One player shared by every bubble in a conversation.
///
/// Per-bubble players would mean two clips talking over each other, and a
/// stack of native decoders held open for a screen the user has scrolled past.
class VoicePlayer {
  static final AudioPlayer _player = AudioPlayer();
  static String? _currentUrl;

  static AudioPlayer get player => _player;
  static String? get currentUrl => _currentUrl;

  static Stream<PlayerState> get stateStream => _player.playerStateStream;
  static Stream<Duration> get positionStream => _player.positionStream;

  /// Start (or resume) [url]. Returns once playback has STARTED.
  ///
  /// The one thing not to do here is `await _player.play()`. In just_audio
  /// that future completes when the clip *finishes*, not when it begins — so
  /// awaiting it pins the caller for the whole recording. The bubble did
  /// exactly that: its spinner never cleared and its guard stayed latched, so
  /// a playing note showed a loading ring and refused to pause.
  static Future<void> play(String url, File file) async {
    if (_currentUrl == url) {
      if (_player.playing) {
        await _player.pause();
        return;
      }
      // Resuming after it ran to the end: without this the play button does
      // nothing, because the position is already sitting at the end.
      if (_player.processingState == ProcessingState.completed) {
        await _player.seek(Duration.zero);
      }
      unawaited(_player.play());
      return;
    }
    _currentUrl = url;
    await _player.setFilePath(file.path);
    unawaited(_player.play());
  }

  /// Pause without forgetting where we are, so play resumes mid-clip.
  static Future<void> pause() async {
    try {
      await _player.pause();
    } catch (_) {}
  }

  static Future<void> stop() async {
    _currentUrl = null;
    try {
      await _player.stop();
    } catch (_) {}
  }
}
