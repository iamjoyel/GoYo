import Nav from './components/Nav.jsx'
import Hero from './components/Hero.jsx'
import Showcase from './components/Showcase.jsx'
import Features from './components/Features.jsx'
import Download from './components/Download.jsx'
import Footer from './components/Footer.jsx'
import ChatBot from './components/bot/ChatBot.jsx'
import SkipLink from './components/SkipLink.jsx'

export default function App() {
  return (
    <>
      <SkipLink target="experience" />
      <Nav />
      <main>
        <Hero />
        <Showcase />
        <Features />
        <Download />
      </main>
      <Footer />
      <ChatBot />
    </>
  )
}
