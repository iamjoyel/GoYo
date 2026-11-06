// Rule-based FAQ brain for Yondr, the site's travel bot.
// Advanced questions fall through to a "contact us" reply with a mail link.

// Support inbox surfaced when a question falls through to "contact us".
export const CONTACT_MAIL_URL = 'mailto:contact@goyonders.com'

const FALLBACK = {
  reply:
    'That one goes deeper than my map covers. Drop the GoYo crew a line and a human will get back to you.',
  gesture: 'shrug',
  mail: true,
}

// keys match whole words/phrases (1 pt), weak keys score half.
const TOPICS = [
  {
    id: 'greeting',
    keys: ['hi', 'hello', 'hey', 'howdy', 'hiya', 'good morning', 'good evening'],
    gesture: 'wave',
    reply:
      "Hey, traveller! I'm Yondr, GoYo's pocket-sized guide. Ask me about exploring spots, planning trips, or meeting people on the road.",
  },
  {
    id: 'thanks',
    keys: ['thanks', 'thank', 'cheers', 'awesome', 'perfect', 'nice'],
    gesture: 'hop',
    reply: 'Anytime. Happy trails!',
  },
  {
    id: 'bye',
    keys: ['bye', 'goodbye', 'later', 'see you', 'ciao'],
    gesture: 'wave',
    reply: 'Safe travels! Come find me if another question packs itself.',
  },
  {
    id: 'addspot',
    keys: ['add a spot', 'add spot', 'submit', 'add place', 'suggest', 'contribute', 'my spot'],
    weak: ['add'],
    gesture: 'nod',
    reply:
      "Found a hidden gem? Add it from the Explore tab. It goes into review, and once approved it's live for every traveller. If it isn't approved, you're told why in your notifications.",
  },
  {
    id: 'review',
    keys: ['review', 'reviewed', 'approved', 'approval', 'rejected', 'moderation', 'pending'],
    gesture: 'nod',
    reply:
      'Every traveller-submitted spot is checked by a review team before it goes live, which keeps the map worth trusting. Rejections come with a written reason, straight to your notifications.',
  },
  {
    id: 'itinerary',
    keys: ['itinerary', 'itineraries', 'plan', 'planner', 'planning', 'builder', 'schedule', 'days'],
    weak: ['trip', 'build'],
    gesture: 'nod',
    reply:
      'Tell the builder where you’re going and how you like to travel, and it drafts a day-by-day plan for you. Reshuffle spots, slide a day complete as you go, and your next trip waits on the home screen.',
  },
  {
    id: 'connect',
    keys: ['connect', 'match', 'matches', 'buddy', 'buddies', 'swipe', 'chat', 'meet', 'people', 'travellers', 'travelers', 'friends'],
    gesture: 'nod',
    reply:
      'Connect shows travellers heading the same way as you. Swipe, match, break the ice with an intro message, and keep chatting live in-app.',
  },
  {
    id: 'safety',
    keys: ['safe', 'safety', 'report', 'verified', 'block', 'privacy', 'secure', 'security'],
    gesture: 'nod',
    reply:
      'Connect profiles are photo-checked, there are report tools built in, and every public spot passes admin review. You also control exactly which notifications reach you.',
  },
  {
    id: 'explore',
    keys: ['explore', 'spots', 'spot', 'map', 'places', 'place', 'nearby', 'discover', 'find'],
    gesture: 'nod',
    reply:
      'The Explore tab is a live map of spots added by travellers and checked by a review team. Filter by category, save the keepers, and get a nudge when something great is nearby.',
  },
  {
    id: 'progress',
    keys: ['level', 'levels', 'points', 'progress', 'reward', 'rewards', 'badges', 'xp', 'coins', 'gamification'],
    gesture: 'hop',
    reply:
      'Check in when you actually visit a spot, add photos, and you’ll climb explorer levels as you travel. Real visits only, no armchair points.',
  },
  {
    id: 'price',
    keys: ['free', 'price', 'cost', 'pay', 'paid', 'subscription', 'premium', 'money'],
    gesture: 'nod',
    reply: 'GoYo is free to download and use, with no subscriptions and no adverts. Get it on the App Store for iPhone and iPad, or on Google Play for Android.',
  },
  {
    id: 'download',
    keys: ['download', 'install', 'ios', 'android', 'iphone', 'ipad', 'app store', 'apple store', 'play store', 'google play', 'available', 'get the app'],
    gesture: 'hop',
    reply:
      'GoYo is on the App Store for iPhone and iPad, and on Google Play for Android. Tap a badge at the top of this page or under the boarding pass at the bottom. On a computer, scan the QR code for your phone instead.',
  },
  {
    id: 'notifications',
    keys: ['notification', 'notifications', 'alerts', 'inbox', 'ping', 'pings'],
    gesture: 'nod',
    reply:
      'Matches, messages and spot updates land in one in-app notification centre, with per-type toggles in settings, so only what you care about pings you.',
  },
  {
    id: 'account',
    keys: ['account', 'sign in', 'sign up', 'login', 'log in', 'google', 'apple', 'password', 'username', 'profile'],
    gesture: 'nod',
    reply:
      'Sign in with Google, or with Apple on iPhone and iPad, with no password to remember. Settings give you a device history you can audit, notification controls, and a username you can change once a month.',
  },
  {
    id: 'darkmode',
    keys: ['dark', 'theme', 'night mode', 'light mode'],
    gesture: 'nod',
    reply:
      'Yes: a full dark theme, easy on the eyes on night buses and 2 a.m. layovers. Flip it any time from your profile.',
  },
  {
    id: 'saved',
    keys: ['saved', 'save', 'bookmark', 'bookmarks', 'favourites', 'favorites', 'sync', 'history'],
    gesture: 'nod',
    reply:
      'Saved spots and itineraries sync to your account, and your next upcoming trip shows up right on the home screen when you open the app.',
  },
  {
    id: 'about',
    keys: ['what is goyo', 'about', 'goyo', 'app'],
    weak: ['what', 'does'],
    gesture: 'wave',
    reply:
      'GoYo is a travel companion app: a map of traveller-added, reviewed spots to explore, an itinerary builder that drafts your days, and Connect, a way to meet travellers heading the same way. Free on iPhone and Android.',
  },
]

function normalize(text) {
  return (
    ' ' +
    text
      .toLowerCase()
      .replace(/[^a-z0-9\s]/g, ' ')
      .split(/\s+/)
      .filter(Boolean)
      .join(' ') +
    ' '
  )
}

export function answer(text) {
  const norm = normalize(text)
  let best = null
  let bestScore = 0

  for (const topic of TOPICS) {
    let score = 0
    for (const key of topic.keys) {
      if (norm.includes(' ' + key + ' ')) score += 1
    }
    for (const key of topic.weak || []) {
      if (norm.includes(' ' + key + ' ')) score += 0.5
    }
    if (score > bestScore) {
      best = topic
      bestScore = score
    }
  }

  // Weak-only matches aren't confident enough to answer with.
  if (!best || bestScore < 1) return { ...FALLBACK }
  return { reply: best.reply, gesture: best.gesture, mail: false }
}

export const QUICK_QUESTIONS = [
  'What is GoYo?',
  'How do itineraries work?',
  'What’s Connect?',
  'Is it free?',
]
