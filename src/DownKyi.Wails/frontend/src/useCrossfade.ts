import { nextTick, shallowRef, watch, type Ref } from 'vue'

export type CrossfadeMode = 'fade' | 'aux-in' | 'aux-out'

// Keep the departing pane mounted only until its transition finishes.
// The caller makes it inert immediately, so commands reach only the new pane.
export function useCrossfade<T extends string>(
  active: Ref<T>, pane: (key: T) => HTMLElement | undefined | null,
  mode: (to: T, from: T) => CrossfadeMode | false, duration: number,
) {
  const leaving = shallowRef<T>()
  watch(active, async (to, from, onCleanup) => {
    const kind = mode(to, from)
    if (!kind || !pane(from) || !matchMedia('(prefers-reduced-motion: no-preference)').matches) return
    leaving.value = from
    let cancelled = false
    const animations: Animation[] = []
    const clearAnimations = () => {
      for (const animation of animations) animation.cancel()
      animations.length = 0
    }
    onCleanup(() => {
      cancelled = true
      clearAnimations()
      leaving.value = undefined
    })
    await nextTick()
    if (cancelled) return
    const oldPane = pane(from)
    const newPane = pane(to)
    if (oldPane && newPane) {
      // Fade the departing pane out early before the incoming pane peaks to avoid ghosting and mid-transition dip.
      const timing = { duration, fill: 'both' as const }
      const outFrames: Keyframe[] = kind === 'aux-out'
        ? [
            { opacity: 1, transform: 'scale(1)', offset: 0, easing: 'ease-in' },
            { opacity: 0, transform: 'scale(.988)', offset: 0.55 },
            { opacity: 0, transform: 'scale(.988)', offset: 1 },
          ]
        : [
            { opacity: 1, offset: 0, easing: 'ease-in' },
            { opacity: 0, offset: 0.55 },
            { opacity: 0, offset: 1 },
          ]
      const inFrames: Keyframe[] = kind === 'aux-in'
        ? [
            { opacity: 0, transform: 'scale(.988)', offset: 0 },
            { opacity: 0, transform: 'scale(.988)', offset: 0.16, easing: 'cubic-bezier(.2,.8,.2,1)' },
            { opacity: 1, transform: 'scale(1)', offset: 1 },
          ]
        : [
            { opacity: 0, offset: 0 },
            { opacity: 0, offset: 0.16, easing: 'ease-out' },
            { opacity: 1, offset: 1 },
          ]
      animations.push(oldPane.animate(outFrames, timing))
      animations.push(newPane.animate(inFrames, timing))
      await Promise.allSettled(animations.map(animation => animation.finished))
      if (cancelled) return
    }
    // Hide or unmount the departing pane before cancelling fill-both animations to prevent a final-frame flash.
    leaving.value = undefined
    await nextTick()
    if (cancelled) return
    clearAnimations()
  })
  return leaving
}
