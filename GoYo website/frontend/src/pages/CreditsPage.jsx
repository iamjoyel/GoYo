import credits from '../../CREDITS.md?raw'
import PageLayout from './PageLayout.jsx'
import PageHeader from '../components/PageHeader.jsx'
import { Contents } from './LegalPage.jsx'
import { Inline, MarkdownBlock, pageParts, parseMarkdown } from '../lib/markdown.js'
import { uniqueSlugs } from '../lib/media.js'

/**
 * goyonders.com/credits: the photos, maps and data GoYo uses, and who made
 * them. The words are CREDITS.md in the project root, which the owner edits
 * by hand; the Terms of Service in the app and on this site link here, so a
 * new credit needs no app release.
 */
export default function CreditsPage() {
  const { title, lead, body } = pageParts(parseMarkdown(credits), 'Credits')
  const sectionBlocks = body.filter((b) => b.type === 'heading' && b.level === 2)
  const ids = uniqueSlugs(sectionBlocks.map((b) => b.text))
  const sections = sectionBlocks.map((b, i) => ({ id: ids[i], text: b.text }))
  const idFor = new Map(sectionBlocks.map((b, i) => [b, ids[i]]))

  return (
    <PageLayout>
      <PageHeader title={title}>
        {lead.map((b, i) =>
          b.type === 'paragraph' ? (
            <p key={i} className="page-lead">
              <Inline text={b.text} />
            </p>
          ) : (
            <MarkdownBlock key={i} block={b} />
          ),
        )}
      </PageHeader>

      <div className="wrap doc">
        {sections.length > 0 && (
          <nav className="toc" aria-label="On this page">
            <Contents sections={sections} />
          </nav>
        )}
        <article className="doc-body">
          {body.map((b, i) => (
            <MarkdownBlock key={i} block={b} id={idFor.get(b)} />
          ))}
        </article>
      </div>
    </PageLayout>
  )
}
