import 'package:flutter_app/services/message_filter.dart';
import 'package:flutter_test/flutter_test.dart';

/// On an encrypted chat the server cannot read the message, so this filter is
/// the only automatic check that runs. Its job is to behave exactly like the
/// server's `contains_banned_words`, so a conversation does not become more
/// permissive simply because both people happen to have keys.
void main() {
  test('catches the plain word', () {
    expect(MessageFilter.isInappropriate('you are a bitch'), isTrue);
  });

  test('catches leetspeak substitutions', () {
    expect(MessageFilter.isInappropriate('sh1t'), isTrue);
    expect(MessageFilter.isInappropriate('f4ggot'), isTrue);
  });

  test('catches derived forms via the stem rule', () {
    expect(MessageFilter.isInappropriate('stop fucking around'), isTrue);
    expect(MessageFilter.isInappropriate('sluts'), isTrue);
  });

  test('catches words fenced in by punctuation', () {
    expect(MessageFilter.isInappropriate('what a *bastard*!'), isTrue);
  });

  test('lets ordinary travel talk through', () {
    for (final ok in const [
      'want to meet at the beach at 6?',
      'The hike was harder than expected but worth it',
      'I am staying in Fort Kochi till Sunday',
      'the escapist crowd at the hostel were great',
      'we ran into a nudist beach by accident',  // "nude" is not a prefix here
    ]) {
      expect(MessageFilter.isInappropriate(ok), isFalse, reason: ok);
    }
  });

  test('inherits the server stem rule, over-matching included', () {
    // "Dickens" starts with a banned stem, so both this and the server's
    // contains_banned_words flag it. That is a false positive, but the wrong
    // fix is to relax it here: that would make encrypted chats more permissive
    // than plaintext ones, which is the exact gap this class exists to close.
    // If it is ever loosened, loosen main.py in the same commit.
    expect(MessageFilter.isInappropriate('Dickens Road is near the station'),
        isTrue);
  });

  test('an empty message is not an offence', () {
    expect(MessageFilter.isInappropriate(''), isFalse);
    expect(MessageFilter.isInappropriate('   '), isFalse);
  });
}
