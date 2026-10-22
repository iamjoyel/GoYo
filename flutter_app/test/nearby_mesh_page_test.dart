import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/nearby_mesh_page.dart';
import 'package:flutter_app/services/mesh_blocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/mesh_fakes.dart';

/// The Offline Nearby page shows two lists, one row per person, and keeps the
/// raw mesh log out of release builds. The old page had four sections that
/// listed one traveller up to four times, and showed every user a
/// "Diagnostics" panel holding ids and their own broadcast text.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final showDiagnostics = NearbyMeshPage.debugShowDiagnostics;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    MeshBlocks.instance.resetForTest();
  });
  tearDown(() => NearbyMeshPage.debugShowDiagnostics = showDiagnostics);

  Future<Phone> pumpPage(WidgetTester tester, {required bool diagnostics}) async {
    final phone = Phone('A', 1);
    await phone.history.saveMeshMessage(
      peerNode: 'bbbbbbbbbbbb',
      peerName: 'Asha',
      msgId: 'm1',
      text: 'see you at the ferry',
      mine: false,
      at: DateTime.now().toIso8601String(),
    );
    phone.svc.log.value = ['12:00:00  link c:x closed'];
    NearbyMeshPage.debugShowDiagnostics = diagnostics;
    // Tall enough that the whole list is built: a lazy list leaves the bottom
    // unbuilt, and "Diagnostics is absent" would then pass for no reason.
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      home: NearbyMeshPage(service: phone.svc),
    ));
    await tester.pumpAndSettle();
    return phone;
  }

  testWidgets('Conversations and Nearby now replace the four old sections',
      (tester) async {
    await pumpPage(tester, diagnostics: false);

    expect(find.text('Conversations'), findsOneWidget);
    expect(find.text('Asha'), findsOneWidget);
    expect(find.text('see you at the ferry'), findsOneWidget);
    expect(find.text('Nearby now'), findsOneWidget);
    expect(find.text('Turn it on to see who is nearby'), findsOneWidget);
    for (final gone in const [
      'Recent conversations',
      'Chats',
      'Nearby GoYo travellers',
      'People on the mesh',
    ]) {
      expect(find.text(gone), findsNothing, reason: gone);
    }
    expect(find.textContaining('(soon)'), findsNothing);
  });

  testWidgets('the mesh log is hidden unless diagnostics are on',
      (tester) async {
    await pumpPage(tester, diagnostics: false);
    expect(find.textContaining('Diagnostics'), findsNothing);

    await pumpPage(tester, diagnostics: true);
    expect(find.text('Diagnostics (1)'), findsOneWidget,
        reason: 'debug builds keep it for field tests');
  });
}
