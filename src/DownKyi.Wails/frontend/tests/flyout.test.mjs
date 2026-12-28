import assert from 'node:assert/strict'
import test from 'node:test'
import { claimFlyout, flyoutPosition, releaseFlyout } from '../src/components/flyout.ts'

test('fractional scales keep the popup on physical pixels inside the viewport', () => {
  for (const devicePixelRatio of [1, 1.25, 1.5, 1.75, 2, 2.25, 2.5, 3, 4]) {
    globalThis.window = { devicePixelRatio }
    for (const [viewport, size, margin] of [[610, 188, 6], [420, 266, 8], [610, 300.5, 8]]) {
      for (const value of [-120, 15.75, 92.25, 191.1, 722]) {
        const pos = flyoutPosition(value, size, viewport, margin)
        assert.ok(pos >= margin && pos + size <= viewport - margin)
        assert.ok(Math.abs(pos * devicePixelRatio - Math.round(pos * devicePixelRatio)) < 1e-8)
        if (value > margin && value + size < viewport - margin) {
          assert.ok(Math.abs(pos - value) <= 0.5 / devicePixelRatio + 1e-8)
        }
      }
    }
  }
  delete globalThis.window
})

test('a DPI change dismisses only the current flyout, even without resize', () => {
  const queries = []
  globalThis.window = {
    devicePixelRatio: 1.25,
    matchMedia(query) {
      const m = Object.assign(new EventTarget(), { query })
      queries.push(m)
      return m
    },
  }
  const closed = []
  const first = () => closed.push('first')
  const second = () => closed.push('second')
  claimFlyout(first)
  claimFlyout(second)
  releaseFlyout(first)
  assert.equal(queries[1].query, '(resolution: 1.25dppx)')
  for (const event of queries) event.dispatchEvent(new Event('change'))
  assert.deepEqual(closed, ['first', 'second'])
  releaseFlyout(second)
  window.devicePixelRatio = 2
  claimFlyout(first)
  assert.equal(queries[2].query, '(resolution: 2dppx)')
  releaseFlyout(first)
  queries[2].dispatchEvent(new Event('change'))
  assert.deepEqual(closed, ['first', 'second'])
  delete globalThis.window
})
