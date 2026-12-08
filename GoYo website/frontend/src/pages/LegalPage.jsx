import { ChevronDown } from 'lucide-react'
import PageLayout from './PageLayout.jsx'
import PageHeader from '../components/PageHeader.jsx'
import { legalDocs, EFFECTIVE_DATE, LAST_UPDATED } from '../lib/legalContent.js'
import { uniqueSlugs } from '../lib/media.js'

function Block({ block, id }) {
  switch (block.type) {
    case 'section':
      return <h2 id={id}>{block.text}</h2>
    case 'sub':
      return <h3>{block.text}</h3>
    case 'link':
      return (
        <p>
          <a href={block.href}>{block.text}</a>
        </p>
      )
    case 'bullets':
      return (
        <ul>
          {block.items.map((item, i) => (
            <li key={i}>{item}</li>
          ))}
        </ul>
      )
    case 'p':
    default:
      return <p>{block.text}</p>
  }
}

export function Contents({ sections }) {
  return (
    <ol className="toc-list">
      {sections.map(({ id, text }) => (
        <li key={id}>
          <a href={`#${id}`}>{text}</a>
        </li>
      ))}
    </ol>
  )
}

/**
 * Full-page render of a legal document: 'privacy' | 'terms' | 'delete-account'.
 * Only the layout lives here; the wording is lib/legalContent.js, kept in sync
 * with the app's legal_pages.dart.
 */
export default function LegalPage({ docId }) {
  const content = legalDocs[docId]
  const sectionBlocks = content.blocks.filter((b) => b.type === 'section')
  const ids = uniqueSlugs(sectionBlocks.map((b) => b.text))
  const sections = sectionBlocks.map((b, i) => ({ id: ids[i], text: b.text }))
  const idFor = new Map(sectionBlocks.map((b, i) => [b, ids[i]]))

  return (
    <PageLayout>
      <PageHeader title={content.title}>
        <p className="doc-effective">
          Effective {EFFECTIVE_DATE} · Last updated {LAST_UPDATED}
        </p>
        <p className="page-lead">{content.subtitle}</p>
      </PageHeader>

      <div className="wrap doc">
        {sections.length > 0 && (
          <>
            <details className="toc-mobile">
              <summary>
                On this page
                <ChevronDown aria-hidden="true" />
              </summary>
              <Contents sections={sections} />
            </details>
            <nav className="toc" aria-label="On this page">
              <Contents sections={sections} />
            </nav>
          </>
        )}
        <article className="doc-body">
          {content.blocks.map((b, i) => (
            <Block key={i} block={b} id={idFor.get(b)} />
          ))}
        </article>
      </div>
    </PageLayout>
  )
}
