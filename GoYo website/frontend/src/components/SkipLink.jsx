/**
 * "Skip to content". Smooth scrolling handles the jump itself, so focus is
 * moved to the target explicitly: the next Tab continues from the content,
 * not from the top of the page.
 */
export default function SkipLink({ target }) {
  const onClick = () => {
    const el = document.getElementById(target)
    if (!el) return
    if (!el.hasAttribute('tabindex')) el.setAttribute('tabindex', '-1')
    el.focus({ preventScroll: true })
  }
  return (
    <a className="skip-link" href={`#${target}`} onClick={onClick}>
      Skip to content
    </a>
  )
}
