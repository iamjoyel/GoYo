import { readFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'
import { answer } from './botBrain.js'

// Yondr answers from fixed copy, so it must tell the same story as the store badges: GoYo is on
// the App Store for iPhone and iPad and on Google Play, and Sign in with Apple is offered on Apple devices.
describe('Yondr on where to get GoYo', () => {
  it.each([
    'Is GoYo on iPhone?',
    'Is it on the App Store?',
    'Can I get it on iPad?',
    'android app?',
    'how do I download it',
  ])('names both stores for %j', (question) => {
    const { reply } = answer(question)
    expect(reply).toMatch(/App Store/)
    expect(reply).toMatch(/Google Play/)
  })

  it('offers Sign in with Apple on iPhone and iPad', () => {
    expect(answer('Can I sign in with Apple?').reply).toMatch(/Apple on iPhone and iPad/)
  })

  it('points a price question at the App Store too', () => {
    expect(answer('Is it free?').reply).toMatch(/App Store/)
  })

  it('says GoYo is on iPhone and Android', () => {
    expect(answer('What is GoYo?').reply).toMatch(/iPhone and Android/)
  })

  it('no longer says the iPhone version is coming', () => {
    expect(readFileSync('src/lib/botBrain.js', 'utf8')).not.toMatch(/on its way|comes with the iPhone/i)
  })
})
