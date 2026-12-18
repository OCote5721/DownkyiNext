let activeCloser: (() => void) | null = null

export function claimFlyout(close: () => void) {
  if (activeCloser && activeCloser !== close) {
    activeCloser()
  }
  activeCloser = close
}

export function releaseFlyout(close: () => void) {
  if (activeCloser === close) {
    activeCloser = null
  }
}
