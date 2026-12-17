import { computed, onMounted, onUnmounted, ref, watch, type Ref } from 'vue'

type ThemeTokens = Record<string, string | number>
type SetThemeFn = (theme: ThemeTokens | null, node?: Document | HTMLElement) => void

interface FluentRuntime {
  setTheme: SetThemeFn
  lightTheme: ThemeTokens
  darkTheme: ThemeTokens
}

const FONT_FAMILY = "'Segoe UI Variable Text', 'Segoe UI', 'Microsoft YaHei UI', sans-serif"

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
          colorNeutralBackground1: '#ffffff',
          colorNeutralBackground1Hover: '#f6f6f6',
          colorNeutralBackground1Pressed: '#efefef',
          colorNeutralBackgroundDisabled: '#f5f5f5',
          colorNeutralForeground1: '#1a1a1a',
          colorNeutralForeground2: '#1a1a1a',
          colorNeutralForeground3: '#5f5f5f',
          colorNeutralForeground4: '#6e6e6e',
          colorNeutralForegroundInverted: '#ffffff',
          colorNeutralForegroundDisabled: '#9e9e9e',
          colorNeutralStroke1: 'rgba(0, 0, 0, 0.08)',
          colorNeutralStroke1Hover: 'rgba(0, 0, 0, 0.12)',
          colorNeutralStroke1Pressed: 'rgba(0, 0, 0, 0.14)',
          colorNeutralStrokeAccessible: 'rgba(0, 0, 0, 0.45)',
          colorNeutralStrokeAccessibleHover: 'rgba(0, 0, 0, 0.6)',
          colorNeutralStrokeAccessiblePressed: 'rgba(0, 0, 0, 0.45)',
          colorNeutralStrokeDisabled: 'rgba(0, 0, 0, 0.06)',
          colorCompoundBrandBackground: '#005fb8',
          colorCompoundBrandBackgroundHover: '#196ebf',
          colorCompoundBrandBackgroundPressed: '#317cc6',
          colorCompoundBrandStroke: '#005fb8',
          colorCompoundBrandStrokeHover: '#196ebf',
          colorCompoundBrandStrokePressed: '#317cc6',
          colorStrokeFocus1: 'transparent',
          colorStrokeFocus2: '#005fb8',
        },
        darkTheme: {
          ...darkBase,
          fontFamilyBase: FONT_FAMILY,
          colorNeutralBackground1: '#323232',
          colorNeutralBackground1Hover: '#3a3a3a',
          colorNeutralBackground1Pressed: '#2c2c2c',
          colorNeutralBackgroundDisabled: '#2a2a2a',
          colorNeutralForeground1: '#ffffff',
          colorNeutralForeground2: '#ffffff',
          colorNeutralForeground3: '#c5c5c5',
          colorNeutralForeground4: '#9e9e9e',
          colorNeutralForegroundInverted: '#000000',
          colorNeutralForegroundDisabled: '#7a7a7a',
          colorNeutralStroke1: 'rgba(255, 255, 255, 0.07)',
          colorNeutralStroke1Hover: 'rgba(255, 255, 255, 0.1)',
          colorNeutralStroke1Pressed: 'rgba(255, 255, 255, 0.06)',
          colorNeutralStrokeAccessible: 'rgba(255, 255, 255, 0.54)',
          colorNeutralStrokeAccessibleHover: 'rgba(255, 255, 255, 0.68)',
          colorNeutralStrokeAccessiblePressed: 'rgba(255, 255, 255, 0.54)',
          colorNeutralStrokeDisabled: 'rgba(255, 255, 255, 0.06)',
          colorCompoundBrandBackground: '#60cdff',
          colorCompoundBrandBackgroundHover: '#58bce9',
          colorCompoundBrandBackgroundPressed: '#4faad4',
          colorCompoundBrandStroke: '#60cdff',
          colorCompoundBrandStrokeHover: '#58bce9',
          colorCompoundBrandStrokePressed: '#4faad4',
          colorStrokeFocus1: 'transparent',
          colorStrokeFocus2: '#60cdff',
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
