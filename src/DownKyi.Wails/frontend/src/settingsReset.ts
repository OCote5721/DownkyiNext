import type { Settings } from '../bindings/downkyinext.local/app/queue/models'

export type SettingsSection = '常规' | '网络' | '视频' | '弹幕'

// Video owns track selection, while Danmaku owns the rendering style.
export function resetSection(section: SettingsSection, current: Settings, initial: Settings): Partial<Settings> {
  switch (section) {
    case '常规': {
      const { directory, directFolder, container, clipboard, autoParse, parseScope, autoDownload, autoUpdateCheck, downloadNotifications, quitWhenDone, theme, uiFont, showSystemProgress } = initial
      return { directory, directFolder, container, clipboard, autoParse, parseScope, autoDownload, autoUpdateCheck, downloadNotifications, quitWhenDone, theme, uiFont, showSystemProgress }
    }
    case '网络': {
      const { network, parallel, engine, transferDir, external } = initial
      return { network, parallel, engine, transferDir, external }
    }
    case '视频': {
      const { ffmpegPath, quality, codec, audio, content, namePattern, attachments } = initial
      return { ffmpegPath, quality, codec, audio, content, namePattern, attachments: { ...attachments, style: current.attachments.style } }
    }
    case '弹幕':
      return { attachments: { ...current.attachments, style: initial.attachments.style } }
  }
}

// Project both values through the same field list used when restoring.
// Empty text inputs that inherit a default should compare like that default.
export function sectionIsDefault(section: SettingsSection, current: Settings, initial: Settings) {
  function fields(source: Settings) {
    const values = resetSection(section, current, source)
    if (section === '视频') values.namePattern ||= initial.namePattern
    if (section === '弹幕' && values.attachments) {
      const style = values.attachments.style
      values.attachments.style = {
        ...style, font: style.font || initial.attachments.style.font,
        customResolution: style.customResolution ?? false,
      }
    }
    return values
  }
  return sameValues(fields(current), fields(initial))
}

function sameValues(a: unknown, b: unknown): boolean {
  if (a === b) return true
  if (!a || !b || typeof a !== 'object' || typeof b !== 'object') return false
  return Object.keys(a).length === Object.keys(b).length &&
    Object.entries(a).every(([key, value]) => Object.hasOwn(b, key) && sameValues(value, Reflect.get(b, key)))
}
