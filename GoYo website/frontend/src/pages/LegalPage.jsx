import PageLayout from './PageLayout.jsx'
import { legalDocs, EFFECTIVE_DATE, LAST_UPDATED } from '../lib/legalContent.js'

function Block({ block }) {
  switch (block.type) {
    case 'section':
      return <h2 className="legal-section">{block.text}</h2>
    case 'sub':
      return <h3 className="legal-sub">{block.text}</h3>
    case 'bullets':
      return (
        <ul className="legal-bullets">
          {block.items.map((item, i) => (
            <li key={i}>{item}</li>
          ))}
        </ul>
      )
    case 'p':
    default:
      return <p className="legal-p">{block.text}</p>
  }
}

/** Full-page render of a legal document. `docId` is 'privacy' | 'terms'. */
export default function LegalPage({ docId }) {
  const content = legalDocs[docId]
  return (
    <PageLayout>
      <article className="prose">
        <h1>{content.title}</h1>
        <p className="legal-effective">
          Effective {EFFECTIVE_DATE} · Last updated {LAST_UPDATED}
        </p>
        <p className="prose-lead">{content.subtitle}</p>
        {content.blocks.map((b, i) => (
          <Block key={i} block={b} />
        ))}
      </article>
    </PageLayout>
  )
}
