import { ArrowRight, Plus } from 'lucide-react'
import Reveal from './Reveal.jsx'
import WordReveal from './WordReveal.jsx'
import { faqsById } from '../lib/faq.js'

// The questions that stand between a visitor and the download, answered
// where they are asked, in the same words as /faq (one source, lib/faq.js).
// The FAQPage structured data stays on faq.html alone.
const ASKED_FIRST = ['free', 'platforms', 'where', 'offline', 'chats']

export default function HomeFaq() {
  return (
    <section className="home-faq" id="faq">
      <div className="wrap home-faq-inner">
        <div className="home-faq-head">
          <WordReveal text="Before you download." className="section-heading" />
          <Reveal as="p" index={1}>
            <a className="link-arrow" href="/faq">
              All questions
              <ArrowRight aria-hidden="true" />
            </a>
          </Reveal>
        </div>
        <Reveal className="home-faq-list">
          {faqsById(ASKED_FIRST).map(({ id, q, a }) => (
            <details className="faq-item" key={id}>
              <summary>
                {q}
                <span className="faq-icon" aria-hidden="true">
                  <Plus />
                </span>
              </summary>
              <p className="faq-answer">{a}</p>
            </details>
          ))}
        </Reveal>
      </div>
    </section>
  )
}
