/// <reference types="node" />
// Auto off's warning on an LG TV asks for OK: CH+ and CH- never reach an LG app, so "any button" would not be true
// there. Every other TV keeps "any button" (sleep-timer.test.ts). The demo lineup at a fixed clock.
import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import { DemoMediaServer } from '../src/core/DemoServer'
import { ChannelBuilder } from '../src/core/GuideGenerator'
import { AppModel } from '../src/app/AppModel'
import '../src/app/AppModelGuide'

if (!('navigator' in globalThis)) Object.defineProperty(globalThis, 'navigator', { configurable: true, value: { language: 'en-US' } })   // the banner's track lists read it (Node 20 has none)
Object.defineProperty(globalThis, 'window', { configurable: true, value: { webOSSystem: { platformBack() {} } } })
const { Platform } = await import('../src/app/Platform')   // after the fake: it reads window as it loads
await import('../src/app/AppModelWatch')

const realNow = Date.now
after(() => { Date.now = realNow })

test('on LG the Auto off warning asks for OK', () => {
  assert.equal(Platform.kind, 'webos')
  const T = new Date(2026, 9, 28, 22, 40).getTime() / 1000
  Date.now = () => T * 1000   // the model and the tune at T: the 4 hours start there
  const m = new AppModel()
  m.later = () => {}
  m.channels = ChannelBuilder.channelsOf(DemoMediaServer.items)
  m.tune(m.channels[0].id, 'live')
  const at = T + 4 * 3600 - 60
  Date.now = () => at * 1000
  m.watchTick(at)
  assert.equal(m.currentToast?.message, 'Still watching? Press OK to keep the channel on.')
})
