import { reactive, watch } from 'vue'
import { DesktopService } from '../bindings/downkyinext.local/app'
import type { UpdatePackage } from '../bindings/downkyinext.local/app/models'
import { messageOf } from './format'

export function useUpdates(enabled: () => boolean) {
  const state = reactive({
    pending: false, checked: false, error: '', tag: '', notice: false,
    packages: [] as UpdatePackage[], preview: false, installable: false, dialog: false,
    check: () => check(false),
    open: () => { state.notice = false; state.dialog = true },
    close: () => { state.dialog = false },
    dismiss: () => { state.notice = false },
  })

  async function check(automatic: boolean) {
    if (state.pending || state.dialog) return
    state.pending = true
    state.error = ''
    try {
      const { tag, packages, preview, installable } = await DesktopService.CheckUpdates()
      if (automatic && !enabled()) return
      state.tag = tag
      state.packages = packages ?? []
      state.preview = preview
      state.installable = installable && !preview
      if (tag && !automatic) state.open()
      state.checked = true
      state.notice = automatic && !!tag
    } catch (err) {
      if (!automatic) state.error = messageOf(err)
    } finally {
      state.pending = false
    }
  }

  watch(enabled, (on, _, cleanup) => {
    if (!on) { state.dismiss(); return }
    const first = setTimeout(() => { if (!state.checked) void check(true) }, 5000)
    const daily = setInterval(() => { void check(true) }, 24 * 60 * 60 * 1000)
    cleanup(() => { clearTimeout(first); clearInterval(daily) })
  }, { immediate: true })
  return state
}

export type Updates = ReturnType<typeof useUpdates>
