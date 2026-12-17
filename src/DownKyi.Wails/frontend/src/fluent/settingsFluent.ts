import { computed, onMounted, onUnmounted, ref, watch, type Ref } from 'vue'

type ThemeTokens = Record<string, string | number>
type SetThemeFn = (theme: ThemeTokens | null, node?: Document | HTMLElement) => void

interface FluentRuntime {
  setTheme: SetThemeFn
  lightTheme: ThemeTokens
  darkTheme: ThemeTokens
}

const FONT_FAMILY = "'Segoe UI', -apple-system, BlinkMacSystemFont, sans-serif"

const FLUENT_SETTINGS_TAGS = [
  'fluent-switch',
  'fluent-checkbox',
  'fluent-text-input',
  'fluent-dropdown',
  'fluent-listbox',
  'fluent-option',
] as const

let runtimePromise: Promise<FluentRuntime> | null = null
let cachedRuntime: FluentRuntime | null = null

export function ensureFluentSettingsRuntime(): Promise<FluentRuntime> {
  if (cachedRuntime) return Promise.resolve(cachedRuntime)
  if (!runtimePromise) {
    runtimePromise = Promise.all([
      import('@fluentui/web-components/switch.js'),
      import('@fluentui/web-components/checkbox.js'),
      import('@fluentui/web-components/text-input.js'),
      import('@fluentui/web-components/dropdown.js'),
      import('@fluentui/web-components/listbox.js'),
      import('@fluentui/web-components/option.js'),
      import('@fluentui/web-components/theme/set-theme.js'),
      import('@fluentui/tokens'),
    ]).then(async ([, , , , , , themeModule, tokensModule]) => {
      await Promise.all(FLUENT_SETTINGS_TAGS.map(tag => customElements.whenDefined(tag)))
      const lightBase = tokensModule.webLightTheme as ThemeTokens
      const darkBase = tokensModule.webDarkTheme as ThemeTokens
      const runtime: FluentRuntime = {
        setTheme: themeModule.setTheme as SetThemeFn,
        lightTheme: {
          ...lightBase,
          fontFamilyBase: FONT_FAMILY,
          colorCompoundBrandBackground: '#0066da',
          colorCompoundBrandBackgroundHover: '#005ac2',
          colorCompoundBrandBackgroundPressed: '#004aa0',
          colorCompoundBrandStroke: '#0066da',
          colorCompoundBrandStrokeHover: '#005ac2',
          colorCompoundBrandStrokePressed: '#004aa0',
        },
        darkTheme: {
          ...darkBase,
          fontFamilyBase: FONT_FAMILY,
          colorNeutralBackground1: '#1f1e1d',
          colorNeutralBackground1Hover: '#2b2a28',
          colorNeutralBackground1Pressed: '#171615',
        },
      }
      cachedRuntime = runtime
      return runtime
    }).catch(error => {
      runtimePromise = null
      throw error
    })
  }
  return runtimePromise
}

export function useFluentSettings(
  getPlatform: () => string,
  getTheme: () => string,
  containerRef: Ref<HTMLElement | undefined>,
) {
  const ready = ref(false)
  const useFluent = computed(() => getPlatform() === 'windows' && ready.value)
  const media = typeof window !== 'undefined' && typeof window.matchMedia === 'function'
    ? window.matchMedia('(prefers-color-scheme: dark)')
    : null
  const systemDark = ref(Boolean(media?.matches))
  let themedHost: HTMLElement | null = null
  let disposed = false

  function onMediaChange(event: MediaQueryListEvent) {
    systemDark.value = event.matches
  }

  function applyTheme() {
    const runtime = cachedRuntime
    const host = containerRef.value
    if (!runtime) return
    if (getPlatform() !== 'windows' || !ready.value || !host) {
      if (themedHost) {
        runtime.setTheme(null, themedHost)
        themedHost = null
      }
      return
    }
    if (themedHost && themedHost !== host) {
      runtime.setTheme(null, themedHost)
    }
    const mode = getTheme()
    const isDark = mode === 'dark' || (mode === 'system' && systemDark.value)
    runtime.setTheme(isDark ? runtime.darkTheme : runtime.lightTheme, host)
    themedHost = host
  }

  watch(getPlatform, platform => {
    if (platform !== 'windows') {
      applyTheme()
      return
    }
    void ensureFluentSettingsRuntime().then(() => {
      if (disposed) return
      ready.value = true
      applyTheme()
    }).catch(() => {
      // Keep fallback controls usable if Web Components registration fails.
    })
  }, { immediate: true })

  watch([ready, getPlatform, getTheme, systemDark, containerRef], () => {
    applyTheme()
  }, { flush: 'post' })

  onMounted(() => {
    media?.addEventListener('change', onMediaChange)
    applyTheme()
  })

  onUnmounted(() => {
    disposed = true
    media?.removeEventListener('change', onMediaChange)
    if (cachedRuntime && themedHost) {
      cachedRuntime.setTheme(null, themedHost)
      themedHost = null
    }
  })

  return { useFluent, fluentReady: ready }
}
