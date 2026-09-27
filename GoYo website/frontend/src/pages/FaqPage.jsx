import { Plus } from 'lucide-react'
import PageLayout from './PageLayout.jsx'
import PageHeader from '../components/PageHeader.jsx'
import Reveal from '../components/Reveal.jsx'
import { FAQS, FAQ_GROUPS, groupFaqs } from '../lib/faq.js'

export default function FaqPage() {
  return (
    <PageLayout>
      <PageHeader
        title="Frequently asked questions"
        lead="Everything you might want to know about GoYo, the free travel app for finding spots, planning road-trip itineraries, and meeting fellow travellers."
      />

      <div className="wrap faq-layout">
        <div>
          {groupFaqs(FAQS, FAQ_GROUPS).map(({ group, items }, i) => (
            <Reveal as="section" index={i} className="faq-group" key={group}>
              <h2>{group}</h2>
              {items.map(({ q, a }) => (
                <details className="faq-item" key={q}>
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
          ))}
        </div>

        <Reveal as="aside" index={1} className="ask-card">
          <h2>Still have a question?</h2>
          <p>Send it to contact@goyonders.com.</p>
          <div className="ask-actions">
            <a className="btn btn--primary" href="mailto:contact@goyonders.com">
              Email us
            </a>
            <a className="btn btn--ghost" href="/">
              Back to home
            </a>
          </div>
        </Reveal>
      </div>
    </PageLayout>
  )
}
