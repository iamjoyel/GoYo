import 'package:flutter_app/connect_page.dart';
import 'package:flutter_test/flutter_test.dart';

/// The padlock's rule, on its own.
///
/// It has been wrong twice, in opposite directions, and both times it lived
/// only inside a build method where nothing could look at it:
///
///   1. It asked `ConnectCrypto.ready()` — "does a key exist for this pair" —
///      and drew a closed padlock over conversations stored entirely in the
///      clear. The icon claimed a property the thread did not have.
///   2. Corrected to "is every row flagged encrypted", it then counted a
///      voice note as a plaintext message, because a voice note is posted
///      with `text: ''` and `encrypted: false` — the AUDIO is sealed, not the
///      row. One voice note reported a fully sealed thread as partly
///      readable, which is the same lie with the sign flipped.
void main() {
  Map<String, dynamic> text(String body, {bool encrypted = true}) =>
      {'id': body.hashCode, 'text': body, 'encrypted': encrypted};

  Map<String, dynamic> voice() => {
        'id': 'v'.hashCode,
        'text': '',
        'encrypted': false,
        'audio_url': 'https://media.goyonders.com/vn/abc.m4a',
      };

  test('no key means not sealed, whatever the rows say', () {
    expect(
        threadIsSealed(hasKey: false, messages: [text('hello')]), isFalse);
  });

  test('an all-sealed thread is sealed', () {
    expect(
        threadIsSealed(
            hasKey: true, messages: [text('one'), text('two')]),
        isTrue);
  });

  test('one readable line is enough to say so', () {
    expect(
        threadIsSealed(hasKey: true, messages: [
          text('sealed'),
          text('sent before there was a key', encrypted: false),
        ]),
        isFalse);
  });

  test('a voice note does not count as a readable message', () {
    // The regression this file exists for: the audio is sealed even though
    // the row is not, so the padlock must not call the thread partly clear.
    expect(
        threadIsSealed(hasKey: true, messages: [text('sealed'), voice()]),
        isTrue,
        reason: 'a voice note carries no words in its row');
  });

  test('a voice-note-only thread is sealed', () {
    expect(threadIsSealed(hasKey: true, messages: [voice()]), isTrue);
  });

  test('a deleted message does not count', () {
    expect(
        threadIsSealed(hasKey: true, messages: [
          text('sealed'),
          {'id': 9, 'text': 'gone', 'encrypted': false, 'deleted': true},
        ]),
        isTrue);
  });

  test('an empty row does not count', () {
    expect(
        threadIsSealed(hasKey: true, messages: [
          text('sealed'),
          {'id': 10, 'text': '', 'encrypted': false},
        ]),
        isTrue);
  });

  test('an empty thread with a key is sealed', () {
    expect(threadIsSealed(hasKey: true, messages: const []), isTrue);
  });
}
