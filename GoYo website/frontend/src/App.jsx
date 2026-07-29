import { useState } from 'react'
import Nav from './components/Nav.jsx'
import Hero from './components/Hero.jsx'
import Showcase from './components/Showcase.jsx'
import Features from './components/Features.jsx'
import Download from './components/Download.jsx'
import Footer from './components/Footer.jsx'
import ChatBot from './components/bot/ChatBot.jsx'
import LegalModal from './components/LegalModal.jsx'

export default function App() {
  const [legalDoc, setLegalDoc] = useState(null)

  return (
    <>
      <a className="skip-link" href="#experience">
        Skip to content
      </a>
      <Nav />
      <main>
        <Hero />
        <Showcase />
        <Features />
        <Download />
      </main>
      <Footer onOpenLegal={setLegalDoc} />
      <ChatBot />
      <LegalModal doc={legalDoc} onClose={() => setLegalDoc(null)} />
    </>
  )
}
