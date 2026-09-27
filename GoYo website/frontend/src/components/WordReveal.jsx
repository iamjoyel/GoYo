import { Fragment } from 'react'
import cx from 'classnames'
import { m } from 'motion/react'
import { EASE_OUT } from '../lib/motion.js'

const WORD = {
  hidden: { y: '110%' },
  shown: { y: '0%', transition: { duration: 0.8, ease: EASE_OUT } },
}

/**
 * A heading whose words rise one after another out of their own masks the
 * first time it scrolls into view, so it reads in the order it is written.
 * Below the fold only: masked words are not "painted" until they arrive.
 * Reduced motion shows the words in place.
 */
export default function WordReveal({ as = 'h2', text, className }) {
  const Tag = m[as]
  const words = text.split(' ')
  return (
    <Tag
      className={cx('words', className)}
      initial="hidden"
      whileInView="shown"
      viewport={{ once: true, amount: 0.6 }}
      transition={{ staggerChildren: 0.06 }}
    >
      {/* The space sits between the masks: inside one it would be trimmed as
          trailing whitespace and the words would run together. */}
      {words.map((word, i) => (
        <Fragment key={i}>
          <span className="word">
            <m.span variants={WORD}>{word}</m.span>
          </span>
          {i < words.length - 1 && ' '}
        </Fragment>
      ))}
    </Tag>
  )
}
