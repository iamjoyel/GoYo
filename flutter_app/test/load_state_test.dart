import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/load_state.dart';
import 'package:flutter_app/services/secure_http.dart'
    show CertificatePinException;
import 'package:http/http.dart' show ClientException;

/// The most repeated defect in this app was a network failure presented as a
/// fact about the world: "No places match your search" after a search that
/// could not run, and on the blocked list -- a safety screen -- "You haven't
/// blocked anyone" after a failed load.
///
/// These pin the classifier the replacement messages are built on, and the
/// rule that no message ever claims something about the content.
void main() {
  group('classifyError', () {
    test('a dead connection is offline, not a server fault', () {
      expect(classifyError(const SocketException('Failed host lookup')),
          LoadFailure.offline);
      expect(classifyError(TimeoutException('too slow')), LoadFailure.offline);
    });

    test('the wrapped form package:http throws is still offline', () {
      // What actually reaches a catch block: ClientException wrapping the
      // SocketException, which is why matching on the type alone is not
      // enough.
      final wrapped = Exception(
          "ClientException with SocketException: Failed host lookup: "
          "'api.goyonders.com' (OS Error: No address associated with "
          "hostname, errno = 7), uri=https://api.goyonders.com/api/app/home");
      expect(classifyError(wrapped), LoadFailure.offline);
    });

    test('a TLS failure is a server problem, not a missing network', () {
      expect(classifyError(const HandshakeException()), LoadFailure.server);
    });

    test('anything unrecognised degrades to a server fault', () {
      expect(classifyError(FormatException('bad json')), LoadFailure.server);
      expect(classifyError('some string'), LoadFailure.server);
    });
  });

  group('classifyStatus', () {
    test('401 and 403 mean the session, not the server', () {
      expect(classifyStatus(401), LoadFailure.unauthorized);
      expect(classifyStatus(403), LoadFailure.unauthorized);
    });

    test('5xx and 404 are server faults', () {
      expect(classifyStatus(500), LoadFailure.server);
      expect(classifyStatus(502), LoadFailure.server);
      expect(classifyStatus(404), LoadFailure.server);
    });
  });

  group('transportFailureName', () {
    // What telemetry records for a request that got no answer. Release builds
    // obfuscate runtimeType, so production read `_dIa`, `_pJa` and `_ZIa`
    // for 736 failed calls and none of them could be told apart.
    test('a failed lookup is dns, bare or wrapped', () {
      expect(
          transportFailureName(const SocketException(
              "Failed host lookup: 'api.goyonders.com'")),
          'dns');
      expect(
          transportFailureName(ClientException(
              "SocketException: Failed host lookup: 'api.goyonders.com' "
              '(OS Error: No address associated with hostname, errno = 7)')),
          'dns');
    });

    test('each other way a request dies has its own name', () {
      expect(transportFailureName(TimeoutException('too slow')), 'timeout');
      expect(transportFailureName(const HandshakeException('bad cert')), 'tls');
      expect(
          transportFailureName(
              const SocketException('Connection refused', port: 443)),
          'refused');
      expect(
          transportFailureName(ClientException(
              'Connection closed before full header was received')),
          'closed');
      expect(transportFailureName(const SocketException('Network is unreachable')),
          'socket');
      expect(transportFailureName(StateError('what')), 'other');
      // secure_http's own failure, should pinning ever be switched on.
      expect(
          transportFailureName(
              const CertificatePinException('not pinned (got ab12)')),
          'pin');
    });
  });

  group('what the traveller is told', () {
    test('a success has no message to give', () {
      const ok = LoadOutcome.ok();
      expect(ok.ok, isTrue);
      expect(ok.message, isEmpty);
    });

    test('every failure says something, and something different', () {
      final seen = <String>{};
      for (final f in LoadFailure.values) {
        final m = LoadOutcome.failed(f).message;
        expect(m.trim(), isNotEmpty, reason: '$f has no message');
        expect(seen.add(m), isTrue, reason: '$f repeats another message');
      }
    });

    test('no message claims anything about the content', () {
      // The whole point: these replace "No places match your search" and
      // "You haven't blocked anyone", so none of them may imply emptiness.
      const forbidden = ['no places', 'no matches', 'nothing', 'empty',
        'none', "haven't blocked", 'no results'];
      for (final f in LoadFailure.values) {
        final m = LoadOutcome.failed(f).message.toLowerCase();
        for (final word in forbidden) {
          expect(m.contains(word), isFalse,
              reason: '$f says "$word", which is a claim about the content');
        }
      }
    });

    test('being offline is named as such', () {
      expect(LoadOutcome.failed(LoadFailure.offline).message.toLowerCase(),
          contains('offline'));
    });

    test('an expired session asks the traveller to sign in', () {
      expect(
          LoadOutcome.failed(LoadFailure.unauthorized).message.toLowerCase(),
          contains('sign in'));
    });
  });
}
