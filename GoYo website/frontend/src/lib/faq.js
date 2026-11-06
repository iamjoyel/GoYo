// FAQ content for /faq and the home page's short list (HomeFaq picks by id).
// faq.test.js checks the FAQPage JSON-LD in faq.html against this list, so
// edit both together. Every claim here is one the store listings or the app's
// code makes: no features ahead of the app, and never "end-to-end" for chat
// (Connect's keys are recoverable so reported messages can be moderated).

export const FAQ_GROUPS = ['About GoYo', 'Using the app', 'Privacy & contact']

export const FAQS = [
  {
    id: 'what',
    group: 'About GoYo',
    q: 'What is GoYo?',
    a: 'GoYo is a free travel app for finding places worth the detour, planning day-by-day trips with real routes and travel times, and meeting fellow travellers. You explore spots on a map, plan a route, check in as you arrive, and connect with people heading the same way.',
  },
  {
    id: 'free',
    group: 'About GoYo',
    q: 'Is GoYo free?',
    a: 'Yes. GoYo is free to download and use, with no subscriptions and no adverts. The XP, levels and GoYo Coins you earn are in-app rewards with no cash value.',
  },
  {
    id: 'platforms',
    group: 'About GoYo',
    q: 'Is GoYo on iPhone?',
    a: 'Yes. GoYo is free on the App Store for iPhone and iPad, and on Google Play for Android. On iPhone and iPad you can sign in with Apple or Google; on Android, with Google.',
  },
  {
    id: 'where',
    group: 'About GoYo',
    q: 'Where does GoYo work?',
    a: 'The map and route-finding work anywhere in the world. Plans are built around GoYo’s own collection of places, which is still growing: it is strongest around Edinburgh and central Scotland, with a few in the Lake District and north Wales, so that is where itineraries are fullest today. Wherever you are, you can add the places you find.',
  },
  {
    id: 'features',
    group: 'Using the app',
    q: 'What can I do with GoYo?',
    a: 'Explore a map of spots and filter by category and rating, plan a single day or a multi-day road trip with real routes, save places, check in when you arrive to earn XP and levels, open saved trips with no signal, and meet other travellers through Connect.',
  },
  {
    id: 'planner',
    group: 'Using the app',
    q: 'How does the itinerary planner work?',
    a: 'Two ways. Quick build plans a day from a place name and the hours you have, in one tap. The trip builder asks a few questions (your dates, pace, how you travel and who’s coming) and drafts a day-by-day plan with real road routes and travel times between every stop. Reorder, add or remove places, and hand any leg to your maps app for navigation.',
  },
  {
    id: 'offline',
    group: 'Using the app',
    q: 'Does GoYo work without signal?',
    a: 'Partly. Map areas you’ve already looked at, and the spots you last loaded, keep showing with no connection, and a trip you’ve saved opens offline. Check-ins made out of range are saved on your phone and sync when you’re back online. GoYo can also find and message other GoYo users nearby over Bluetooth, with no internet at all. Planning a new trip and route-finding need a connection.',
  },
  {
    id: 'checkins',
    group: 'Using the app',
    q: 'How do check-ins, XP and coins work?',
    a: 'When you reach a spot, slide to complete. GoYo confirms you’re really there with your phone’s GPS (within 150 metres), and you earn XP and level up. GoYo Coins are a virtual reward tied to your progress: they have no monetary value and can’t be bought or cashed out.',
  },
  {
    id: 'connect',
    group: 'Using the app',
    q: 'What is Connect?',
    a: 'Connect helps you find other GoYo travellers heading where you’re going. Filter by shared interests, languages and distance, send a short hello, and chat once you’ve both connected. You choose what your profile shows, and reporting and automated photo checks help keep it safe. Connect is for adults (18+).',
  },
  {
    id: 'chats',
    group: 'Privacy & contact',
    q: 'Are my chats private?',
    a: 'Messages are encrypted in transit and stored encrypted. They are not end-to-end encrypted: if a message is reported, GoYo’s moderators can read it to keep Connect safe. You can report or block anyone at any time.',
  },
  {
    id: 'data',
    group: 'Privacy & contact',
    q: 'Is my data private?',
    a: 'GoYo collects only what it needs to run, never sells your personal data, and uses no adverts, third-party trackers or third-party analytics. Location is used to check you in and to show travellers near you; you can say no and still use most of the app. You can delete your account from inside the app at any time. The Privacy Policy has the full detail.',
  },
  {
    id: 'contact',
    group: 'Privacy & contact',
    q: 'How do I contact GoYo?',
    a: 'Email contact@goyonders.com, or use the chat bot on the homepage. For privacy questions use privacy@goyonders.com; for help, support@goyonders.com.',
  },
]

/** The FAQs with these ids, in the order asked for. */
export function faqsById(ids) {
  return ids.map((id) => {
    const faq = FAQS.find((f) => f.id === id)
    if (!faq) throw new Error(`No FAQ with id "${id}"`)
    return faq
  })
}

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
