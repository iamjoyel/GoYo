/// "1 meal", "2 meals" -- the summary chips read "1 meals" without this.
/// Top-level and pure so the pluralisation is testable on its own.
///
/// It lived in `saved_page.dart`, where the trip summary used it correctly and
/// no other screen could reach it: Explore's count pill built "1 spots" by
/// hand and the itinerary header "1 saved spots" (QA A-02, A-05). One rule,
/// one place, for every screen that counts something.
String countLabel(int count, String noun) =>
    '$count $noun${count == 1 ? '' : 's'}';
