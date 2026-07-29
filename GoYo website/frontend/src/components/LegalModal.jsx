import { useEffect } from 'react'
import { legalDocs, EFFECTIVE_DATE } from '../lib/legalContent.js'

function Block({ block }) {
  switch (block.type) {
    case 'section':
      return <h3 className="legal-section">{block.text}</h3>
    case 'sub':
      return <h4 className="legal-sub">{block.text}</h4>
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

/** Full-screen overlay showing a legal document. `doc` is 'privacy' | 'terms' | null. */
export default function LegalModal({ doc, onClose }) {
  const content = doc ? legalDocs[doc] : null

  // Close on Escape; lock body scroll while open.
  useEffect(() => {
    if (!content) return undefined
    const onKey = (e) => {
      if (e.key === 'Escape') onClose()
    }
    document.addEventListener('keydown', onKey)
    const prevOverflow = document.body.style.overflow
    document.body.style.overflow = 'hidden'
    return () => {
      document.removeEventListener('keydown', onKey)
      document.body.style.overflow = prevOverflow
    }
  }, [content, onClose])

  if (!content) return null

  return (
    <div
      className="legal-overlay"
      role="dialog"
      aria-modal="true"
      aria-label={content.title}
      onClick={onClose}
    >
      <div className="legal-panel" onClick={(e) => e.stopPropagation()}>
        <header className="legal-panel-head">
          <h2>{content.title}</h2>
          <button
            type="button"
            className="legal-close"
            aria-label="Close"
            onClick={onClose}
          >
            ×
          </button>
        </header>
        <div className="legal-scroll">
          <p className="legal-effective">
            Effective {EFFECTIVE_DATE} · Last updated {EFFECTIVE_DATE}
          </p>
          <p className="legal-subtitle">{content.subtitle}</p>
          {content.blocks.map((block, i) => (
            <Block key={i} block={block} />
          ))}
          <p className="legal-footnote">GoYo · Version 1.0.0</p>
        </div>
      </div>
    </div>
  )
}
