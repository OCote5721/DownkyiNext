<script setup lang="ts" generic="T extends string | number | boolean">
import { computed, onMounted, onUnmounted, ref, useId, watch } from 'vue'
import SelectMenu, { type SelectOption } from '../SelectMenu.vue'
import type { FluentDropdownElement, FluentListboxElement, FluentOptionElement } from '../../fluent/elements'

const props = withDefaults(defineProps<{
  modelValue: T
  options: ReadonlyArray<SelectOption<T>>
  label: string
  disabled?: boolean
  title?: string
  useFluent?: boolean
}>(), {
  disabled: false,
  title: undefined,
  useFluent: false,
})

const emit = defineEmits<{
  'update:modelValue': [value: T]
  change: [value: T]
}>()

const labelId = useId()
const dropdownEl = ref<FluentDropdownElement>()
const listboxEl = ref<FluentListboxElement>()
let controlObserver: MutationObserver | null = null

const selectedIndex = computed(() =>
  props.options.findIndex(item => Object.is(item.value, props.modelValue)),
)

function closePopup() {
  const dropdown = dropdownEl.value
  if (dropdown?.open) {
    dropdown.listbox?.hidePopover()
  }
}

function syncControlMeta() {
  const dropdown = dropdownEl.value
  if (!dropdown) return
  const disabled = Boolean(props.disabled)
  dropdown.toggleAttribute('disabled', disabled)
  if (Boolean(dropdown.disabled) !== disabled) {
    dropdown.disabled = disabled
  }
  const control = dropdown.control ?? dropdown.querySelector<HTMLElement>('[slot="control"]')
  if (control) {
    control.setAttribute('aria-labelledby', labelId)
    if (control instanceof HTMLButtonElement) {
      control.disabled = disabled
    }
  }
}

function syncSelection() {
  const dropdown = dropdownEl.value
  const listbox = listboxEl.value
  if (!dropdown || !listbox) return
  syncControlMeta()
  const targetIndex = selectedIndex.value
  const optionNodes = Array.from(listbox.querySelectorAll('fluent-option')) as FluentOptionElement[]
  const dropdownDisabled = Boolean(props.disabled)
  optionNodes.forEach((option, index) => {
    const optDisabled = dropdownDisabled || Boolean(props.options[index]?.disabled)
    option.toggleAttribute('disabled', optDisabled)
    if (Boolean(option.disabled) !== optDisabled) {
      option.disabled = optDisabled
    }
    const isSelected = index === targetIndex
    if (Boolean(option.selected) !== isSelected) {
      option.selected = isSelected
    }
  })
  if (typeof listbox.selectedIndex === 'number') {
    listbox.selectedIndex = targetIndex
  }
}

function observeControlSlot() {
  controlObserver?.disconnect()
  controlObserver = null
  const dropdown = dropdownEl.value
  if (!dropdown || !props.useFluent) return
  if (dropdown.control || dropdown.querySelector('[slot="control"]')) {
    syncSelection()
    return
  }
  controlObserver = new MutationObserver(() => {
    if (dropdown.control || dropdown.querySelector('[slot="control"]')) {
      syncSelection()
      controlObserver?.disconnect()
      controlObserver = null
    }
  })
  controlObserver.observe(dropdown, { childList: true })
}

function onFluentChange() {
  const dropdown = dropdownEl.value
  if (!dropdown) return
  const selectedOption = dropdown.selectedOptions?.[0]
  const raw = selectedOption?.value ?? dropdown.value
  if (raw === null || raw === undefined || raw === '') return
  const index = Number(raw)
  const item = Number.isInteger(index) ? props.options[index] : undefined
  if (!item || item.disabled) return
  if (Object.is(item.value, props.modelValue)) return
  emit('update:modelValue', item.value)
  emit('change', item.value)
}

function onKeydownCapture(event: KeyboardEvent) {
  const dropdown = dropdownEl.value
  if (!dropdown || props.disabled) return

  if (!dropdown.open) {
    if (event.key === 'Tab') {
      // Prevent upstream BaseDropdown.keydownHandler from opening the popover on Tab.
      event.stopPropagation()
      return
    }
    if (event.key === 'Enter') {
      // Prevent the slotted native button from synthesizing a click that immediately closes the popup.
      event.preventDefault()
      event.stopPropagation()
      dropdown.listbox?.showPopover()
      return
    }
    return
  }

  if (event.key === 'Escape') {
    // First Escape closes the popup and restores focus on the combobox; second Escape blurs via App.vue.
    event.preventDefault()
    event.stopPropagation()
    dropdown.activeIndex = dropdown.selectedIndex
    dropdown.listbox?.hidePopover()
    dropdown.focus()
    return
  }

  if (event.key === 'Tab') {
    // Close without committing a highlighted item when tabbing away.
    event.stopPropagation()
    dropdown.activeIndex = dropdown.selectedIndex
    dropdown.listbox?.hidePopover()
    return
  }

  if (event.key === 'Enter') {
    event.preventDefault()
    return
  }

  if (event.key === 'Home' || event.key === 'End') {
    const enabled = dropdown.enabledOptions
    if (!enabled.length) return
    event.preventDefault()
    event.stopPropagation()
    dropdown.activeIndex = event.key === 'Home' ? 0 : enabled.length - 1
  }
}

function onOutsideScroll(event: Event) {
  const dropdown = dropdownEl.value
  if (!dropdown?.open) return
  const target = event.target as Node | null
  if (target && listboxEl.value?.contains(target)) return
  closePopup()
}

function onSelectMenuUpdate(value: T) {
  emit('update:modelValue', value)
}

function onSelectMenuChange(value: T) {
  emit('change', value)
}

watch([() => props.modelValue, () => props.options, () => props.useFluent, dropdownEl, listboxEl], () => {
  if (!props.useFluent) return
  observeControlSlot()
  syncSelection()
  queueMicrotask(syncSelection)
}, { flush: 'post' })

watch(() => props.disabled, disabled => {
  if (disabled) closePopup()
  if (props.useFluent) {
    syncSelection()
    queueMicrotask(syncSelection)
  }
}, { flush: 'post' })

onMounted(() => {
  document.addEventListener('scroll', onOutsideScroll, true)
  window.addEventListener('resize', closePopup)
  if (props.useFluent) {
    observeControlSlot()
    syncSelection()
    queueMicrotask(syncSelection)
  }
})

onUnmounted(() => {
  controlObserver?.disconnect()
  controlObserver = null
  document.removeEventListener('scroll', onOutsideScroll, true)
  window.removeEventListener('resize', closePopup)
  closePopup()
})
</script>

<template>
  <div
    v-if="useFluent"
    class="setting-row fluent-row fluent-dropdown-row"
    :class="{ disabled }"
    :title="title"
  >
    <span :id="labelId" class="setting-label">{{ label }}</span>
    <fluent-dropdown
      ref="dropdownEl"
      size="small"
      :disabled.attr="disabled ? '' : null"
      :aria-labelledby="labelId"
      @keydown.capture="onKeydownCapture"
      @change="onFluentChange"
    >
      <fluent-listbox ref="listboxEl">
        <fluent-option
          v-for="(item, index) in options"
          :key="`${index}-${String(item.value)}`"
          :value="String(index)"
          :text="item.label"
          :disabled.attr="(disabled || item.disabled) ? '' : null"
          :selected="index === selectedIndex || undefined"
        >
          <span slot="checked-indicator" class="winui-option-pill" aria-hidden="true" />
          {{ item.label }}
        </fluent-option>
      </fluent-listbox>
    </fluent-dropdown>
  </div>
  <div v-else class="setting-row" :title="title">
    <span :id="labelId" class="setting-label">{{ label }}</span>
    <SelectMenu
      :model-value="modelValue"
      :options="options"
      :disabled="disabled"
      :aria-labelledby="labelId"
      @update:model-value="onSelectMenuUpdate"
      @change="onSelectMenuChange"
    />
  </div>
</template>
