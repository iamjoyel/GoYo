import { describe, expect, it } from 'vitest'
import { PHOTO_WIDTHS, SCREEN_WIDTHS, slugify, srcSet, uniqueSlugs, widthsFor } from './media.js'

describe('widthsFor', () => {
  it('never enlarges: a narrow source tops out at its own width', () => {
    expect(widthsFor(680, SCREEN_WIDTHS)).toEqual([400, 680])
    expect(widthsFor(720, SCREEN_WIDTHS)).toEqual([400, 720])
  })

  it('skips a step too close to the source to be worth a second file', () => {
    expect(widthsFor(1080, SCREEN_WIDTHS)).toEqual([400, 700, 1000])
  })

  it('keeps a source smaller than every step as a single width', () => {
    expect(widthsFor(320, SCREEN_WIDTHS)).toEqual([320])
  })
})

describe('srcSet', () => {
  it('lists every width as a w-descriptor candidate', () => {
    expect(srcSet('/photos/hero', [800, 1400], 'avif')).toBe(
      '/photos/hero-800.avif 800w, /photos/hero-1400.avif 1400w',
    )
  })

  it('works from the shared width tables', () => {
    expect(srcSet('/photos/hero-p', PHOTO_WIDTHS.portrait, 'webp').split(', ')).toHaveLength(
      PHOTO_WIDTHS.portrait.length,
    )
    expect(srcSet('/screens/explore', SCREEN_WIDTHS, 'avif')).toContain('/screens/explore-400.avif 400w')
  })
})

describe('slugify', () => {
  it('drops list numbering and punctuation', () => {
    expect(slugify('1. Information we collect')).toBe('information-we-collect')
    expect(slugify('12) Changes to these terms')).toBe('changes-to-these-terms')
  })

  it('folds case, apostrophes and ampersands', () => {
    expect(slugify('Children’s Privacy & Safety')).toBe('childrens-privacy-and-safety')
  })

  it('never returns an empty id', () => {
    expect(slugify('—')).toBe('section')
  })
})

describe('uniqueSlugs', () => {
  it('suffixes repeats so every anchor is unique', () => {
    expect(uniqueSlugs(['Contact us', 'Your rights', 'Contact us', 'Contact us'])).toEqual([
      'contact-us',
      'your-rights',
      'contact-us-2',
      'contact-us-3',
    ])
  })
})
