import { onMounted, ref, useId, watch } from 'vue'
import type { FluentToggleElement } from '../../fluent/elements'

export interface SettingToggleProps {
  modelValue: boolean
  label: string
  disabled?: boolean
  title?: string
  useFluent?: boolean
}

export function useFluentToggle(
  props: SettingToggleProps,
  emitChange: (next: boolean) => void,
) {
  const labelId = useId()
  const fluentEl = ref<FluentToggleElement>()

  function syncFluentState() {
    const el = fluentEl.value
    if (!el) return
    const disabled = Boolean(props.disabled)
    // Sync both HTML attribute and DOM property so BaseCheckbox.connectedCallback does not overwrite disabled.
    el.toggleAttribute('disabled', disabled)
    if (Boolean(el.disabled) !== disabled) {
      el.disabled = disabled
    }
    if (Boolean(el.checked) !== props.modelValue) {
      el.checked = props.modelValue
    }
  }

  function onNativeChange(event: Event) {
    if (props.disabled) return
    const next = (event.target as HTMLInputElement).checked
    if (next === props.modelValue) return
    emitChange(next)
  }

  function onFluentChange(event: Event) {
    if (props.disabled) return
    const target = event.currentTarget as FluentToggleElement | null
    if (!target) return
    const next = Boolean(target.checked)
    if (next === props.modelValue) return
    emitChange(next)
  }

  function onRowClick() {
    if (props.disabled) return
    const el = fluentEl.value
    if (!el) return
    el.focus()
    el.click()
  }

  watch([() => props.modelValue, () => props.disabled, () => props.useFluent, fluentEl], () => {
    syncFluentState()
    queueMicrotask(syncFluentState)
  }, { flush: 'post' })

  onMounted(() => {
    syncFluentState()
    queueMicrotask(syncFluentState)
  })

  return { labelId, fluentEl, onNativeChange, onFluentChange, onRowClick }
}
