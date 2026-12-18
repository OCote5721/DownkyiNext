import { nextTick, onMounted, onUnmounted, watch, type Ref } from 'vue'

/**
 * Animates a WinUI 3 SelectionIndicator pill across tabs using a connected
 * stretch-and-settle curve when switching tabs, while respecting reduced motion.
 */
export function useSlidingIndicator(
  containerRef: Ref<HTMLElement | undefined>,
  indicatorRef: Ref<HTMLElement | undefined>,
  getIndex: () => number,
  enabled: () => boolean,
  pillWidth: number,
) {
  let lastCenter: number | null = null
  let activeAnim: Animation | null = null
  let observer: ResizeObserver | null = null

  function measureCenter(index: number): number | null {
    const container = containerRef.value
    if (!container || index < 0) return null
    const buttons = container.querySelectorAll<HTMLElement>(':scope > button')
    const target = buttons[index]
    if (!target || target.offsetWidth === 0) return null
    return target.offsetLeft + target.offsetWidth / 2
  }

  function apply(animate: boolean) {
    const el = indicatorRef.value
    if (!el || !enabled()) {
      lastCenter = null
      return
    }
    const center = measureCenter(getIndex())
    if (center === null) {
      activeAnim?.cancel()
      activeAnim = null
      el.style.opacity = '0'
      el.style.width = `${pillWidth}px`
      lastCenter = null
      return
    }

    const left = Math.round(center - pillWidth / 2)
    const reduce = typeof matchMedia === 'function' && matchMedia('(prefers-reduced-motion: reduce)').matches
    const prev = lastCenter
    lastCenter = center

    activeAnim?.cancel()
    activeAnim = null
    el.style.opacity = '1'
    el.style.width = `${pillWidth}px`
    el.style.left = `${left}px`

    if (!animate || reduce || prev === null || Math.abs(center - prev) < 1) {
      if (animate && !reduce && prev === null) {
        activeAnim = el.animate(
          [
            { opacity: 0, transform: 'scaleX(0.3)' },
            { opacity: 1, transform: 'scaleX(1)' },
          ],
          { duration: 160, easing: 'cubic-bezier(0.1, 0.9, 0.2, 1)' },
        )
      }
      return
    }

    const fromLeft = Math.round(prev - pillWidth / 2)
    const span = Math.abs(center - prev)
    const stretch = Math.min(span * 0.65 + pillWidth, span + pillWidth)
    const movingRight = center > prev
    const midLeft = movingRight
      ? fromLeft + Math.round((span + pillWidth - stretch) * 0.42)
      : left + Math.round((span + pillWidth - stretch) * 0.58)

    activeAnim = el.animate(
      [
        { left: `${fromLeft}px`, width: `${pillWidth}px` },
        { left: `${midLeft}px`, width: `${Math.round(stretch)}px`, offset: 0.36 },
        { left: `${left}px`, width: `${pillWidth}px` },
      ],
      { duration: 240, easing: 'cubic-bezier(0.1, 0.9, 0.2, 1)' },
    )
  }

  watch(getIndex, () => {
    void nextTick(() => apply(true))
  })

  watch(enabled, isOn => {
    if (isOn) void nextTick(() => apply(false))
    else lastCenter = null
  })

  onMounted(() => {
    void nextTick(() => apply(false))
    if (typeof ResizeObserver !== 'undefined') {
      observer = new ResizeObserver(() => apply(false))
      if (containerRef.value) observer.observe(containerRef.value)
    }
  })

  watch(containerRef, (next, prev) => {
    if (!observer) return
    if (prev) observer.unobserve(prev)
    if (next) {
      observer.observe(next)
      void nextTick(() => apply(false))
    }
  })

  onUnmounted(() => {
    activeAnim?.cancel()
    observer?.disconnect()
  })
}
