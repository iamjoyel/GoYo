import 'dart:async';
import 'dart:convert';

import 'package:flutter_app/services/push_registration_memo.dart';
import 'package:flutter_app/services/push_service.dart';
import 'package:flutter_app/services/session_token_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Every sign-in posted `/api/app/push/register` twice, ~35 ms apart
/// (production logs, 2026-10-02). Sign-out deletes the FCM token, so the next
/// sign-in's getToken() mints a new one and FCM announces it through
/// onTokenRefresh as well: the listener _signIn had just wired posted it, and
/// _signIn, finding the memo not yet written, posted the same token again.
/// These tests pin that a registration of the same token under the same
/// session joins the one in flight, and what must still post on its own.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final push = PushService.instance;

  /// Every `/push/register` the service sent, in order, and the replies the
  /// test releases by hand -- held, so a second call lands while the first
  /// post is still out.
  late List<http.Request> posts;
  late List<Completer<http.Response>> replies;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'session_token': 'session-tok-1',
      'user_email': 'ada@example.com',
    });
    // Loaded up front, as it is long before any registration in the app.
    // Otherwise the call that triggers the load resumes after the calls
    // behind it, and the tests would race in an order production never sees.
    await SharedPreferences.getInstance();
    posts = [];
    replies = [];
    // Swapped, never saved and restored: reading the real one first would
    // build the pinned HttpClient the test binding warns about.
    push.client = MockClient((request) {
      // signOut()'s unregister answers at once; only registrations are held.
      if (!request.url.path.endsWith('/push/register')) {
        return Future.value(http.Response('{}', 200));
      }
      posts.add(request);
      final reply = Completer<http.Response>();
      replies.add(reply);
      return reply.future;
    });
  });

  tearDown(() async {
    for (final reply in replies) {
      if (!reply.isCompleted) reply.complete(http.Response('{}', 200));
    }
    await pumpEventQueue();
    // The service is a singleton: a sign-out drops what this test left
    // registered or in flight before the next one starts.
    push.signOut();
    await pumpEventQueue();
  });

  String tokenOf(http.Request request) =>
      (jsonDecode(request.body) as Map<String, dynamic>)['token'] as String;

  test('a second registration while the first post is out joins it', () async {
    // The production race: the refresh listener's post is out when _signIn
    // registers the same token.
    final first = push.registerForTest('fcm-1');
    await pumpEventQueue();
    expect(posts, hasLength(1));

    var secondDone = false;
    final second =
        push.registerForTest('fcm-1').then((_) => secondDone = true);
    await pumpEventQueue();
    expect(posts, hasLength(1),
        reason: 'The same token under the same session was posted twice.');
    expect(secondDone, isFalse,
        reason: 'The joiner must wait for the shared post, not skip it.');

    replies.single.complete(http.Response('{}', 200));
    await Future.wait([first, second]);
    expect(secondDone, isTrue);
    expect(posts, hasLength(1));
    expect(
      await PushRegistrationMemo.isFresh(
        token: 'fcm-1',
        auth: 'Bearer session-tok-1',
        email: 'ada@example.com',
      ),
      isTrue,
    );
  });

  test('two registrations started together post once', () async {
    // Both are still reading the session when the second starts.
    final both = Future.wait([
      push.registerForTest('fcm-1'),
      push.registerForTest('fcm-1'),
    ]);
    await pumpEventQueue();
    expect(posts, hasLength(1));
    replies.single.complete(http.Response('{}', 200));
    await both;
    expect(posts, hasLength(1));
  });

  test('another token posts on its own', () async {
    final first = push.registerForTest('fcm-1');
    final second = push.registerForTest('fcm-2');
    await pumpEventQueue();
    expect(posts.map(tokenOf), unorderedEquals(['fcm-1', 'fcm-2']));
    for (final reply in replies) {
      reply.complete(http.Response('{}', 200));
    }
    await Future.wait([first, second]);
  });

  test('another session posts on its own', () async {
    final first = push.registerForTest('fcm-1');
    await pumpEventQueue();
    await SessionTokenStore.instance.write('session-tok-2');
    final second = push.registerForTest('fcm-1');
    await pumpEventQueue();
    expect(posts, hasLength(2));
    expect(posts.map((p) => p.headers['Authorization']),
        ['Bearer session-tok-1', 'Bearer session-tok-2']);
    for (final reply in replies) {
      reply.complete(http.Response('{}', 200));
    }
    await Future.wait([first, second]);
  });

  test('a day after the post landed, the same token registers again',
      () async {
    final first = push.registerForTest('fcm-1');
    await pumpEventQueue();
    replies.single.complete(http.Response('{}', 200));
    await first;

    // A finished registration must not be joined: tomorrow's launch has to
    // reach the server. Restamped a day back, as the memo is by then.
    await PushRegistrationMemo.record(
      token: 'fcm-1',
      auth: 'Bearer session-tok-1',
      email: 'ada@example.com',
      now: DateTime.now().subtract(const Duration(hours: 25)),
    );
    final again = push.registerForTest('fcm-1');
    await pumpEventQueue();
    expect(posts, hasLength(2));
    replies.last.complete(http.Response('{}', 200));
    await again;
  });

  test('a failed post is not joined by the retry', () async {
    final first = push.registerForTest('fcm-1');
    await pumpEventQueue();
    replies.single.completeError(http.ClientException('offline'));
    await first;

    final retry = push.registerForTest('fcm-1');
    await pumpEventQueue();
    expect(posts, hasLength(2));
    replies.last.complete(http.Response('{}', 200));
    await retry;
  });

  test('a refresh of the same token after its 200 posts nothing', () async {
    // FCM can raise onTokenRefresh with the token just registered after that
    // post has come back: too late to join it, and nothing left to change.
    final first = push.registerForTest('fcm-1');
    await pumpEventQueue();
    replies.single.complete(http.Response('{}', 200));
    await first;

    final refresh = push.registerForTest('fcm-1');
    await pumpEventQueue();
    expect(posts, hasLength(1),
        reason: 'A token registered under this session a moment ago was '
            'posted again.');
    await refresh;
  });

  test('a rotated token after the 200 still posts', () async {
    final first = push.registerForTest('fcm-1');
    await pumpEventQueue();
    replies.single.complete(http.Response('{}', 200));
    await first;

    final rotated = push.registerForTest('fcm-2');
    await pumpEventQueue();
    expect(posts.map(tokenOf), ['fcm-1', 'fcm-2']);
    replies.last.complete(http.Response('{}', 200));
    await rotated;
  });

  test('after a sign-out wipes prefs, the same token registers again',
      () async {
    final first = push.registerForTest('fcm-1');
    await pumpEventQueue();
    replies.single.complete(http.Response('{}', 200));
    await first;

    // main.dart's order: PushService.signOut(), then the session token and
    // prefs.clear().
    push.signOut();
    await SessionTokenStore.instance.clear();
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    // Back under the same session token, as a passkey sign-in after an
    // offline sign-out is, so only the wiped memo can make this post.
    await prefs.setString('user_email', 'ada@example.com');
    await SessionTokenStore.instance.write('session-tok-1');
    final again = push.registerForTest('fcm-1');
    await pumpEventQueue();
    expect(posts, hasLength(2));
    replies.last.complete(http.Response('{}', 200));
    await again;
  });

  test('a sign-in right after a sign-out does not join the old post',
      () async {
    // Same token and the same session: a passkey sign-in after an offline
    // sign-out reuses the session token the logout never revoked. The old
    // post's 200 is discarded (it landed after the sign-out), so joining it
    // would leave the new sign-in registered for nobody.
    final before = push.registerForTest('fcm-1');
    await pumpEventQueue();
    expect(posts, hasLength(1));

    push.signOut();
    final after = push.registerForTest('fcm-1');
    await pumpEventQueue();
    expect(posts, hasLength(2),
        reason: 'The sign-in joined a registration its sign-out abandoned.');

    replies.first.complete(http.Response('{}', 200));
    await before;
    expect(
      await PushRegistrationMemo.isFresh(
        token: 'fcm-1',
        auth: 'Bearer session-tok-1',
        email: 'ada@example.com',
      ),
      isFalse,
      reason: 'A 200 landing after the sign-out records nothing.',
    );
    replies.last.complete(http.Response('{}', 200));
    await after;
    expect(
      await PushRegistrationMemo.isFresh(
        token: 'fcm-1',
        auth: 'Bearer session-tok-1',
        email: 'ada@example.com',
      ),
      isTrue,
    );
  });

  test('a registration a sign-out overtook posts nothing for the next one '
      'to join', () async {
    // Still reading the session when the sign-out lands. Posting then would
    // put a registration in flight after signOut() forgot the last one, and
    // the sign-in right behind would join a post whose 200 is discarded.
    final stale = push.registerForTest('fcm-1');
    push.signOut();
    final fresh = push.registerForTest('fcm-1');
    await pumpEventQueue();
    expect(posts, hasLength(1));
    replies.single.complete(http.Response('{}', 200));
    await Future.wait([stale, fresh]);
    expect(
      await PushRegistrationMemo.isFresh(
        token: 'fcm-1',
        auth: 'Bearer session-tok-1',
        email: 'ada@example.com',
      ),
      isTrue,
      reason: 'The sign-in joined the overtaken post and recorded nothing.',
    );
  });
}
