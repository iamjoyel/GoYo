import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/nearby_chat_page.dart';
import 'package:flutter_app/nearby_mesh_page.dart';
import 'package:flutter_app/services/mesh_blocks.dart';
import 'package:flutter_app/services/nearby_rules.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/mesh_fakes.dart';

/// The Offline Nearby page and chat: one page in the order a traveller needs
/// it, every warning behind the (i) button, requests answered in place, a ⋯
/// menu on every person, and a chat that opens only for a connection.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final showDiagnostics = NearbyMeshPage.debugShowDiagnostics;
  const asha = 'bbbbbbbbbbbb';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    MeshBlocks.instance.resetForTest();
  });
  tearDown(() => NearbyMeshPage.debugShowDiagnostics = showDiagnostics);

  Future<void> pumpApp(WidgetTester tester, Widget home) async {
    // Tall enough that the whole list is built: a lazy list leaves the bottom
    // unbuilt, and "Diagnostics is absent" would then pass for no reason.
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      home: home,
    ));
    await tester.pumpAndSettle();
  }

  Future<Phone> pumpPage(WidgetTester tester,
      {bool diagnostics = false, String lastText = 'see you at the ferry'}) async {
    final phone = Phone('A', 1);
    await phone.history.saveMeshMessage(
      peerNode: asha,
      peerName: 'Asha',
      msgId: 'm1',
      text: lastText,
      mine: false,
      at: DateTime.now().toIso8601String(),
    );
    phone.svc.log.value = ['12:00:00  link c:x closed'];
    NearbyMeshPage.debugShowDiagnostics = diagnostics;
    await pumpApp(tester, NearbyMeshPage(service: phone.svc));
    return phone;
  }

  testWidgets('one page: Bluetooth, modes, Nearby, chats, privacy',
      (tester) async {
    await pumpPage(tester);

    expect(find.text('Offline Nearby'), findsOneWidget);
    expect(find.text('Bluetooth'), findsOneWidget);
    expect(find.byType(Switch), findsOneWidget);
    for (final mode in const ['Invisible', 'Discoverable', 'Trusted']) {
      expect(find.text(mode), findsOneWidget, reason: mode);
    }
    expect(find.text('Nobody can find or message you.'), findsOneWidget,
        reason: 'Invisible is the default');
    expect(find.textContaining('Broadcast'), findsOneWidget);
    expect(find.text('Nearby'), findsOneWidget);
    expect(find.text('Chats'), findsOneWidget);
    expect(find.text('Asha'), findsOneWidget);
    expect(find.text('see you at the ferry'), findsOneWidget);
    expect(find.text('Privacy & safety'), findsOneWidget);
    for (final gone in const ['Conversations', 'Nearby now']) {
      expect(find.text(gone), findsNothing, reason: gone);
    }
  });

  testWidgets('the warnings and tips live behind the (i) button',
      (tester) async {
    await pumpPage(tester);
    expect(find.text('Every new chat starts as a request'), findsNothing);
    await tester.tap(find.byTooltip('About Offline Nearby'));
    await tester.pumpAndSettle();
    expect(find.text('Every new chat starts as a request'), findsOneWidget);
    expect(find.text('Stay safe'), findsOneWidget);
    expect(find.text('About this trip'), findsNothing,
        reason: 'the shared notes card is titled for Nearby here');
  });

  testWidgets('choosing a mode changes it and says what it means',
      (tester) async {
    final phone = await pumpPage(tester);
    await tester.tap(find.text('Trusted'));
    await tester.pumpAndSettle();
    expect(phone.contacts.mode.value, NearbyMode.trusted);
    expect(find.textContaining('Only people you’ve accepted'), findsOneWidget);
  });

  testWidgets('Discoverable ends after its hour even with Bluetooth off',
      (tester) async {
    final phone = await pumpPage(tester);
    await phone.contacts.setMode(NearbyMode.discoverable,
        now: DateTime.now().subtract(const Duration(minutes: 61)));
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(phone.contacts.mode.value, NearbyMode.trusted);
    expect(find.textContaining('min left'), findsNothing);
  });

  testWidgets('a request is answered on the page, and a decline is silent',
      (tester) async {
    final phone = Phone('A', 1);
    await phone.contacts.addRequest(
        node: 'cccccccccccc',
        name: 'Cy',
        text: 'Hi! Heading to the falls?',
        id: 'r1',
        now: DateTime.now());
    await pumpApp(tester, NearbyMeshPage(service: phone.svc));

    expect(find.text('Message requests · 1'), findsOneWidget);
    expect(find.text('Hi! Heading to the falls?'), findsOneWidget);
    await tester.tap(find.text('Decline'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Message requests'), findsNothing);
    expect(phone.contacts.incoming.value, isEmpty);
    expect(find.textContaining('isn’t told'), findsOneWidget);
  });

  testWidgets('every chat row has the ⋯ menu, with Block last',
      (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    for (final a in const ['Mute', 'Hide from Nearby', 'Report', 'Block']) {
      expect(find.text(a), findsOneWidget, reason: a);
    }
    final block = tester.getTopLeft(find.text('Block')).dy;
    expect(block, greaterThan(tester.getTopLeft(find.text('Report')).dy));
  });

  testWidgets('the mesh log is hidden unless diagnostics are on',
      (tester) async {
    await pumpPage(tester, diagnostics: false);
    expect(find.textContaining('Diagnostics'), findsNothing);

    await pumpPage(tester, diagnostics: true);
    expect(find.text('Diagnostics (1)'), findsOneWidget,
        reason: 'debug builds keep it for field tests');
  });

  group('chat', () {
    Future<Phone> pumpChat(WidgetTester tester, {String text = 'hello'}) async {
      final phone = Phone('A', 1);
      await phone.history.saveMeshMessage(
        peerNode: asha,
        peerName: 'Asha',
        msgId: 'm1',
        text: text,
        mine: false,
        at: DateTime.now().toIso8601String(),
      );
      final chat = phone.svc.conversationFor(asha, nameHint: 'Asha');
      await chat.loading;
      await pumpApp(tester, NearbyChatPage(chat: chat, service: phone.svc));
      return phone;
    }

    testWidgets('the composer opens only for a connection', (tester) async {
      final phone = await pumpChat(tester);
      expect(find.byType(TextField), findsNothing);
      expect(find.textContaining('You can chat once'), findsOneWidget);

      await phone.contacts.connect(asha, 'Asha');
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('their request is accepted or declined in the chat',
        (tester) async {
      final phone = await pumpChat(tester);
      await phone.contacts.addRequest(
          node: asha, name: 'Asha', text: 'Hi', id: 'r1', now: DateTime.now());
      await tester.pumpAndSettle();
      expect(find.textContaining('wants to connect'), findsOneWidget);
      expect(find.text('Accept'), findsOneWidget);
    });

    testWidgets('a message asking for a code carries a warning, and stays',
        (tester) async {
      await pumpChat(tester, text: 'tell me the OTP you got');
      expect(find.text('tell me the OTP you got'), findsOneWidget);
      expect(find.textContaining('Asks for a code'), findsOneWidget);
    });
  });
}
