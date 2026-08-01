import 'package:flutter_app/services/mesh_routes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final t0 = DateTime(2026, 1, 1, 12, 0, 0);

  test('first announce establishes a route', () {
    final rt = RouteTable();
    expect(rt.observe('bob', 1, 0, 'linkA', t0), isTrue);
    expect(rt.nextHop('bob'), 'linkA');
    expect(rt.hopsTo('bob'), 0);
  });

  test('a fresher sequence wins even if the path is longer', () {
    final rt = RouteTable();
    rt.observe('bob', 5, 1, 'linkA', t0); // 1 hop via A
    // Newer announce (seq 6) reaches us the long way (3 hops) via B — take it,
    // because it's fresher information about where bob is now.
    expect(rt.observe('bob', 6, 3, 'linkB', t0), isTrue);
    expect(rt.nextHop('bob'), 'linkB');
    expect(rt.hopsTo('bob'), 3);
  });

  test('at equal freshness the shorter path wins; a worse one is ignored', () {
    final rt = RouteTable();
    rt.observe('bob', 5, 3, 'linkB', t0); // 3 hops
    expect(rt.observe('bob', 5, 1, 'linkA', t0), isTrue); // 1 hop — better
    expect(rt.nextHop('bob'), 'linkA');
    // A same-seq, longer path must not replace the good one.
    expect(rt.observe('bob', 5, 4, 'linkC', t0), isFalse);
    expect(rt.nextHop('bob'), 'linkA');
  });

  test('a stale (older-seq) announce is ignored', () {
    final rt = RouteTable();
    rt.observe('bob', 9, 2, 'linkA', t0);
    expect(rt.observe('bob', 8, 0, 'linkB', t0), isFalse); // older → ignore
    expect(rt.nextHop('bob'), 'linkA');
  });

  test('re-hearing the current route keeps it alive past the expiry window', () {
    final rt = RouteTable();
    rt.observe('bob', 5, 1, 'linkA', t0);
    // 50s later we hear the same route again (same seq, same link) → refresh.
    final t50 = t0.add(const Duration(seconds: 50));
    expect(rt.observe('bob', 5, 1, 'linkA', t50), isFalse); // no route change
    // 40s after that (90s from t0) a 60s expiry must NOT drop it.
    rt.expire(t0.add(const Duration(seconds: 90)), const Duration(seconds: 60));
    expect(rt.nextHop('bob'), 'linkA');
  });

  test('a route not re-heard within the TTL is aged out', () {
    final rt = RouteTable();
    rt.observe('bob', 5, 1, 'linkA', t0);
    rt.expire(t0.add(const Duration(seconds: 61)), const Duration(seconds: 60));
    expect(rt.nextHop('bob'), isNull);
    expect(rt.length, 0);
  });

  test('dropping a downed link forgets every route through it', () {
    final rt = RouteTable();
    rt.observe('bob', 1, 1, 'linkA', t0);
    rt.observe('carol', 1, 2, 'linkA', t0);
    rt.observe('dave', 1, 1, 'linkB', t0);
    rt.dropLink('linkA');
    expect(rt.nextHop('bob'), isNull);
    expect(rt.nextHop('carol'), isNull);
    expect(rt.nextHop('dave'), 'linkB'); // untouched
  });

  test('observe reports true only when the chosen next hop changes', () {
    final rt = RouteTable();
    expect(rt.observe('bob', 1, 1, 'linkA', t0), isTrue); // new
    expect(rt.observe('bob', 2, 1, 'linkA', t0), isFalse); // fresher, same hop
    expect(rt.observe('bob', 3, 1, 'linkB', t0), isTrue); // fresher, new hop
  });
}
