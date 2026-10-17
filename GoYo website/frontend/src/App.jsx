import Nav from './components/Nav.jsx'
import Hero from './components/Hero.jsx'
import WhyGoyo from './components/WhyGoyo.jsx'
import Showcase from './components/Showcase.jsx'
import Features from './components/Features.jsx'
import HomeFaq from './components/HomeFaq.jsx'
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
        <WhyGoyo />
        <Showcase />
        <Features />
        <HomeFaq />
        <Download />
      </main>
      <Footer />
      <ChatBot />
    </>
  )
}
