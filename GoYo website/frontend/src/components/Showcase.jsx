import StoryScroll from './StoryScroll.jsx'

const CHAPTERS = [
  {
    id: 'explore',
    title: 'A map of places worth the detour.',
    body: 'Every spot is added by travellers and checked by a review team before it goes live. Filter by what you’re into and save the keepers.',
    screen: 'explore',
    demo: 'explore',
    alt: 'The GoYo Explore map of Scotland, with category filters and top places to visit',
  },
  {
    id: 'plan',
    title: 'Five days, planned in five taps.',
    body: 'Tell the builder where you’re going and how you travel. It drafts every day; reshuffle spots, then slide a day complete as you go.',
    screen: 'itinerary',
    demo: 'itinerary',
    alt: 'A GoYo itinerary for Edinburgh, with walking times between Scott Monument, the Royal Mile and the National Museum',
  },
  {
    id: 'connect',
    title: 'Company, if you want it.',
    body: 'Swipe through travellers heading the same way. Match, break the ice with an intro, and keep chatting in-app. Reporting and photo checks keep it honest.',
    screen: 'connect',
    demo: 'connect',
    alt: 'A traveller card in GoYo Connect, with interests, languages and distance',
  },
]

// `.showcase` is also what the chat bot watches to step aside while this plays.
export default function Showcase() {
  return <StoryScroll id="experience" className="showcase" chapters={CHAPTERS} />
}
