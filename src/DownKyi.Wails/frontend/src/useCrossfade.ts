import { nextTick, shallowRef, watch, type Ref } from 'vue'

// Keep the departing v-show pane mounted only until its fade finishes.
// The caller makes it inert immediately, so commands reach only the new pane.
export function useCrossfade<T extends string>(
  active: Ref<T>, pane: (key: T) => HTMLElement | undefined | null,
  enabled: () => boolean, duration: number,
) {
  const leaving = shallowRef<T>()
  watch(active, async (to, from, onCleanup) => {
    if (!enabled() || !pane(from) || !matchMedia('(prefers-reduced-motion: no-preference)').matches) return
    leaving.value = from
    let cancelled = false
    const animations: Animation[] = []
    onCleanup(() => {
      cancelled = true
      for (const animation of animations) animation.cancel()
      leaving.value = undefined
    })
    await nextTick()
    if (cancelled) return
    const oldPane = pane(from)
    const newPane = pane(to)
    if (oldPane && newPane) {
      // Stagger the opacity peaks to limit overlapping text at the midpoint.
      const timing = { duration, easing: 'ease-in-out', fill: 'both' as const }
      animations.push(oldPane.animate({ opacity: [1, .28, 0] }, timing))
      animations.push(newPane.animate({ opacity: [0, .28, 1] }, timing))
      await Promise.allSettled(animations.map(animation => animation.finished))
      if (cancelled) return
      for (const animation of animations) animation.cancel()
      animations.length = 0
    }
    leaving.value = undefined
  })
  return leaving
}
