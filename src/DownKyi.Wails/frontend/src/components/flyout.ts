type Close = () => void
let active: { close: Close, resolution?: MediaQueryList } | undefined

// CSS viewport dimensions can stay unchanged when crossing monitors.
export function claimFlyout(close: Close) {
  if (active?.close === close) return
  if (active) {
    const previous = active.close
    releaseFlyout(previous)
    previous()
  }
  const resolution = window.matchMedia?.(`(resolution: ${window.devicePixelRatio || 1}dppx)`)
  resolution?.addEventListener('change', close, { once: true })
  active = { close, resolution }
}

export function releaseFlyout(close: Close) {
  if (active?.close !== close) return
  active.resolution?.removeEventListener('change', close)
  active = undefined
}

// Clamp first, then snap to the nearest physical pixel at fractional scaling.
export function flyoutPosition(value: number, extent: number, viewport: number, margin: number) {
  const dpr = window.devicePixelRatio || 1
  const low = Math.ceil(margin * dpr)
  const high = Math.floor((viewport - extent - margin) * dpr)
  return Math.max(low, Math.min(Math.round(value * dpr), high)) / dpr
}
