// The wizard showed "Edinburgh Base" as the pre-filled accommodation for
// every trip, whatever the destination -- a fabricated place name presented
// as if the traveller had chosen it. The payload was already guarded
// (itinerary_wizard._baseLoc falls back to the area centre when the base is
// not set), so this was the SCREEN disagreeing with what was actually sent.
import 'package:flutter_app/models/itinerary_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  _staleAreaTests();
  group('effectiveBaseName', () {
    test('an unset base reads as the area, which is what is actually used', () {
      expect(
        effectiveBaseName(
            stayIsSet: false, stayName: '', areaName: 'City of Edinburgh'),
        'City of Edinburgh',
      );
      // ...and for a trip nowhere near Scotland it says the right city.
      expect(
        effectiveBaseName(stayIsSet: false, stayName: '', areaName: 'Paris'),
        'Paris',
      );
    });

    test('a base the traveller chose is shown as they set it', () {
      expect(
        effectiveBaseName(
            stayIsSet: true,
            stayName: 'The Balmoral',
            areaName: 'City of Edinburgh'),
        'The Balmoral',
      );
    });

    test('nothing known reads as nothing, never as an invented place', () {
      expect(effectiveBaseName(stayIsSet: false, stayName: '', areaName: null),
          '');
      // A set-but-blank base falls back rather than showing an empty label.
      expect(
        effectiveBaseName(stayIsSet: true, stayName: '', areaName: 'Paris'),
        'Paris',
      );
    });
  });
}

void _staleAreaTests() {
  group('isStaleAreaResponse', () {
    test('a reply for what is still typed is used', () {
      expect(isStaleAreaResponse('Edinburgh', 'Edinburgh'), isFalse);
      expect(isStaleAreaResponse('Edinburgh', '  Edinburgh '), isFalse);
    });

    test('a reply that lost the race to the traveller is dropped', () {
      // They typed "Edinburgh", then picked a result before it came back --
      // the field now holds the full name, and applying the reply put their
      // own choice back in the list beneath its own confirmation card.
      expect(
        isStaleAreaResponse(
            'Edinburgh', 'City of Edinburgh, Alba / Scotland, United Kingdom'),
        isTrue,
      );
      // Or they simply kept typing.
      expect(isStaleAreaResponse('Edin', 'Edinburgh'), isTrue);
    });
  });
}
