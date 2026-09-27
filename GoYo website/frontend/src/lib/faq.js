// FAQ content for /faq. faq.test.js checks the FAQPage JSON-LD in faq.html
// against this list, so edit both together.

export const FAQ_GROUPS = ['About GoYo', 'Using the app', 'Privacy & contact']

export const FAQS = [
  {
    group: 'About GoYo',
    q: 'What is GoYo?',
    a: 'GoYo is a free travel app for discovering places worth the detour, building day-by-day road-trip itineraries, and meeting fellow travellers. You explore spots on a map, plan a route, check in as you arrive, and connect with people heading the same way.',
  },
  {
    group: 'About GoYo',
    q: 'Is GoYo free?',
    a: 'Yes. GoYo is free to download and use. There are no subscriptions or hidden fees. The coins and levels you earn are in-app rewards with no cash value.',
  },
  {
    group: 'Using the app',
    q: 'What can I do with GoYo?',
    a: 'Explore a map of curated spots, filter by category and rating, build multi-day itineraries with real driving routes, save places, check in when you arrive to earn XP and levels, and use Connect to meet other travellers.',
  },
  {
    group: 'Using the app',
    q: 'How does the itinerary planner work?',
    a: 'Answer a few quick questions and GoYo drafts a day-by-day plan with the best-rated spots, real road routes between them, and travel times. You can reorder stops, add or remove places, and hand off to your maps app for navigation.',
  },
  {
    group: 'Using the app',
    q: 'What is Connect?',
    a: 'Connect is GoYo’s traveller-matching feature. Adults (18+) can discover others heading the same way, break the ice with an intro, and chat in-app. Reporting and automated photo checks help keep the community safe.',
  },
  {
    group: 'About GoYo',
    q: 'Which places and countries does GoYo cover?',
    a: 'GoYo works worldwide. Spots are shown on an OpenStreetMap-based map and routes are calculated globally, so you can plan trips anywhere.',
  },
  {
    group: 'Using the app',
    q: 'How do check-ins, XP and coins work?',
    a: 'When you actually arrive at a spot you can check in to earn XP and level up. GoYo Coins are a virtual reward tied to your progress. They have no monetary value and can’t be bought or cashed out.',
  },
  {
    group: 'Privacy & contact',
    q: 'Is my data private?',
    a: 'GoYo only collects what it needs to run the service, stores passwords securely, and never sells your personal data. See the Privacy Policy (linked in the footer) for the full detail.',
  },
  {
    group: 'About GoYo',
    q: 'What platforms is GoYo on?',
    a: 'GoYo is built for iOS and Android. The apps are coming soon to the App Store and Google Play.',
  },
  {
    group: 'Privacy & contact',
    q: 'How do I contact GoYo?',
    a: 'Email contact@goyonders.com, or use the chat bot on the homepage. For privacy questions use privacy@goyonders.com; for help, support@goyonders.com.',
  },
]

/** [{ group, items }] in the order of `groups`; each group keeps page order. */
export function groupFaqs(faqs, groups) {
  const byGroup = new Map(groups.map((group) => [group, []]))
  for (const faq of faqs) {
    const bucket = byGroup.get(faq.group)
    if (!bucket) throw new Error(`FAQ "${faq.q}" is in unknown group "${faq.group}"`)
    bucket.push(faq)
  }
  return groups.map((group) => ({ group, items: byGroup.get(group) }))
}
