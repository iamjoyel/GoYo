import StoryScroll from './StoryScroll.jsx'

// The visitor's own journey: find a place, plan around it, go and check in,
// keep going without signal, and meet people on the way. Every line is a
// claim the Play listing or the app's code makes; `points` are the specifics
// a reader at a desk wants beside the phone.
const CHAPTERS = [
  {
    id: 'explore',
    title: 'A map of places worth the detour.',
    body: 'Famous sights and the spots travellers add, on one map. Every spot is checked by a review team before it goes live.',
    points: [
      'Filter by category and minimum rating',
      'Opening hours, entry cost and ratings on every spot',
      'Save the keepers for later',
    ],
    screen: 'explore',
    demo: 'explore',
    // Opening a place is this chapter's story; checking in is chapter three's.
    demoProps: { browse: true },
    alt: 'The GoYo Explore map of Scotland, with category filters and top places to visit',
  },
  {
    id: 'plan',
    title: 'Plan your next adventure.',
    body: 'Name a place for a one-tap day out, or let the trip builder draft a multi-day road trip around your dates and pace.',
    points: [
      'Real roads and travel times between every stop',
      'Drag to reorder, swap anything, hand off to your maps app',
      'Your next trip waits on the home screen',
    ],
    screen: 'itinerary',
    demo: 'itinerary',
    alt: 'A GoYo itinerary for Edinburgh, with walking times between Scott Monument, the Royal Mile and the National Museum',
  },
  {
    id: 'xp',
    title: 'Travel, and earn XP.',
    body: 'When you reach a spot, slide to complete. GPS confirms you’re within 150 metres, so every level is earned on the ground.',
    points: ['XP and levels for real visits only', 'Add your photos to the places you’ve been'],
    screen: 'checkin',
    demo: 'checkin',
    alt: 'A GoYo spot card for Salisbury Crags, with +15 XP for checking in when you get there',
  },
  {
    id: 'offline',
    title: 'Keeps working with no signal.',
    body: 'Download an area before you set off. The map, its spots and route-finding keep working offline.',
    points: [
      'Check-ins made out of range sync when you’re back online',
      'Message nearby GoYo users over Bluetooth, no internet needed',
    ],
    screen: 'offline',
    alt: 'GoYo’s Offline maps screen, with an area around Edinburgh and Dundee framed to save for offline use',
  },
  {
    id: 'connect',
    title: 'Company, if you want it.',
    body: 'Find GoYo travellers heading your way, filtered by interests, languages and distance. Say hello, and chat once you’ve both connected.',
    points: [
      'Chats and voice notes encrypted with a key unique to each conversation',
      'Report or block anyone, any time',
    ],
    screen: 'connect',
    demo: 'connect',
    alt: 'A traveller card in GoYo Connect, with interests, languages and distance',
  },
]

// `.showcase` is also what the chat bot watches to step aside while this plays.
export default function Showcase() {
  return <StoryScroll id="experience" className="showcase" chapters={CHAPTERS} />
}
