import ParallaxMedia from './ParallaxMedia.jsx'
import Photo from './Photo.jsx'
import Reveal from './Reveal.jsx'

/** The opening of a content page: title, lead, and an optional photo card. */
export default function PageHeader({ title, lead, photo, photoAlt, children }) {
  return (
    <header className="wrap page-head">
      <Reveal as="h1" fade={false}>
        {title}
      </Reveal>
      {lead && (
        <Reveal as="p" index={1} fade={false} className="page-lead">
          {lead}
        </Reveal>
      )}
      {children}
      {photo && (
        <Reveal index={2} fade={false} className="page-photo">
          <ParallaxMedia>
            <Photo name={photo} alt={photoAlt} portrait priority sizes="(min-width: 1280px) 1200px, 100vw" />
          </ParallaxMedia>
        </Reveal>
      )}
    </header>
  )
}
