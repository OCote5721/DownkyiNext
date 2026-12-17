<script lang="ts">
let closeActiveMenu: (() => void) | null = null
</script>

<script setup lang="ts" generic="T extends string | number | boolean">
import { computed, inject, type Ref, nextTick, onUnmounted, ref, useId, watch } from 'vue'

export type SelectOption<V = string | number | boolean> = {
  value: V
  label: string
  disabled?: boolean
}

const props = withDefaults(defineProps<{
  modelValue: T
  options: ReadonlyArray<SelectOption<T>>
  disabled?: boolean
  ariaLabel?: string
  ariaLabelledby?: string
}>(), {
  disabled: false,
  ariaLabel: undefined,
  ariaLabelledby: undefined,
})

const emit = defineEmits<{
  'update:modelValue': [value: T]
  change: [value: T]
}>()

const platform = inject<Ref<string>>('platform')
const nativeValue = computed({
  get: () => props.modelValue,
  set: (value: T) => choose(props.options.findIndex(item => Object.is(item.value, value))),
})

const open = ref(false)
const keyboardNavigation = ref(false)
const positioned = ref(false)
const activeIndex = ref(0)
const trigger = ref<HTMLButtonElement>()
const labelEl = ref<HTMLSpanElement>()
const panel = ref<HTMLDivElement>()
const popupStyle = ref<Record<string, string>>({})
const listId = useId()
const teleportTarget = ref<string | HTMLElement>('.app-shell')
const teleportDisabled = ref(true)

const selectedIndex = computed(() =>
  props.options.findIndex(item => Object.is(item.value, props.modelValue)),
)
const currentLabel = computed(() =>
  selectedIndex.value >= 0 ? props.options[selectedIndex.value].label : '',
)

function firstEnabledIndex(): number {
  return props.options.findIndex(item => !item.disabled)
}

function lastEnabledIndex(): number {
  for (let i = props.options.length - 1; i >= 0; i--) {
    if (!props.options[i].disabled) return i
  }
  return -1
}

function nextEnabledIndex(from: number, step: 1 | -1): number {
  for (let i = from + step; i >= 0 && i < props.options.length; i += step) {
    if (!props.options[i].disabled) return i
  }
  return from
}

function positionPopup() {
  const el = panel.value
  const label = labelEl.value
  const button = trigger.value
  if (!el || !label || !button) return

  const margin = 8
  const maxHeight = Math.max(80, Math.min(340, window.innerHeight - margin * 2))
  const triggerRect = button.getBoundingClientRect()
  const labelRect = label.getBoundingClientRect()

  const minWidth = Math.min(window.innerWidth - margin * 2, Math.ceil(triggerRect.width) + 10)

  // Reset sizing constraints before measuring natural popup dimensions.
  el.style.maxHeight = `${maxHeight}px`
  el.style.minWidth = `${minWidth}px`
  el.style.left = '0px'
  el.style.top = '0px'
  el.scrollTop = 0

  const panelRect = el.getBoundingClientRect()
  const optionLabels = el.querySelectorAll<HTMLElement>('.select-option-label')
  const anchorIndex = selectedIndex.value >= 0 ? selectedIndex.value : 0
  const anchorLabel = optionLabels[anchorIndex] ?? optionLabels[0]

  let left = triggerRect.left
  let top = triggerRect.top
  let offsetY = 0

  if (anchorLabel) {
    const anchorRect = anchorLabel.getBoundingClientRect()
    const offsetX = anchorRect.left - panelRect.left
    offsetY = anchorRect.top - panelRect.top
    left = labelRect.left - offsetX
    top = labelRect.top - offsetY
  }

  const width = panelRect.width
  const height = panelRect.height

  if (left + width > window.innerWidth - margin) {
    left = Math.max(margin, window.innerWidth - margin - width)
  }
  if (left < margin) left = margin

  top = Math.max(margin, Math.min(top, window.innerHeight - margin - height))
  el.scrollTop = Math.max(0, Math.round(offsetY - (labelRect.top - top)))

  // Reveal from the trigger without scaling the text, even at the viewport edges.
  const dpr = window.devicePixelRatio || 1
  popupStyle.value = {
    '--clip-top': Math.max(0, triggerRect.top - top) + 'px',
    '--clip-bottom': Math.max(0, top + height - triggerRect.bottom) + 'px',
    left: `${Math.round(left * dpr) / dpr}px`,
    top: `${Math.round(top * dpr) / dpr}px`,
    maxHeight: `${maxHeight}px`,
    minWidth: `${minWidth}px`,
  }
  positioned.value = true
}

function attachListeners() {
  document.addEventListener('pointerdown', onOutsidePointerDown, true)
  document.addEventListener('scroll', onOutsideScroll, true)
  window.addEventListener('blur', closeWithoutFocus)
  window.addEventListener('resize', closeWithoutFocus)
}

function detachListeners() {
  document.removeEventListener('pointerdown', onOutsidePointerDown, true)
  document.removeEventListener('scroll', onOutsideScroll, true)
  window.removeEventListener('blur', closeWithoutFocus)
  window.removeEventListener('resize', closeWithoutFocus)
}

async function openMenu(fromKeyboard = false) {
  if (props.disabled || !props.options.length || open.value) return
  keyboardNavigation.value = fromKeyboard
  if (closeActiveMenu && closeActiveMenu !== closeWithoutFocus) {
    closeActiveMenu()
  }
  closeActiveMenu = closeWithoutFocus
  const host = trigger.value?.closest('.app-shell')
  if (host instanceof HTMLElement) {
    teleportTarget.value = host
    teleportDisabled.value = false
  } else {
    teleportDisabled.value = true
  }
  const initial = selectedIndex.value >= 0 && !props.options[selectedIndex.value]?.disabled
    ? selectedIndex.value
    : firstEnabledIndex()
  activeIndex.value = initial >= 0 ? initial : 0
  positioned.value = false
  open.value = true
  attachListeners()
  await nextTick()
  positionPopup()
  // Apply the visible state before moving keyboard focus into the list.
  await nextTick()
  panel.value?.focus({ preventScroll: true })
}

function close(restoreFocus = true) {
  if (!open.value) return
  if (closeActiveMenu === closeWithoutFocus) closeActiveMenu = null
  open.value = false
  positioned.value = false
  detachListeners()
  if (restoreFocus) {
    trigger.value?.focus({ preventScroll: true })
  }
}

function closeWithoutFocus() {
  close(false)
}

function toggle() {
  if (open.value) close(true)
  else void openMenu()
}

function choose(index: number) {
  const item = props.options[index]
  if (!item || item.disabled) return
  const changed = !Object.is(item.value, props.modelValue)
  close(true)
  if (changed) {
    emit('update:modelValue', item.value)
    emit('change', item.value)
  }
}

function onOutsidePointerDown(event: PointerEvent) {
  const node = event.target as Node | null
  if (!node) return
  if (panel.value?.contains(node) || trigger.value?.contains(node)) return
  close(false)
}

function onOutsideScroll(event: Event) {
  const node = event.target as Node | null
  if (node && panel.value?.contains(node)) return
  close(false)
}

function scrollOptionIntoView(index: number) {
  const option = panel.value?.querySelectorAll<HTMLElement>('.select-option')[index]
  option?.scrollIntoView({ block: 'nearest' })
}

function onTriggerKeydown(event: KeyboardEvent) {
  if (props.disabled || event.isComposing) return
  if ((event.key === 'F4' && !event.altKey) || event.key === 'ArrowDown' || event.key === 'ArrowUp' || event.key === 'Enter' || event.key === ' ') {
    event.preventDefault()
    void openMenu(true)
  }
}

function onListKeydown(event: KeyboardEvent) {
  if (event.isComposing) return
  keyboardNavigation.value = true
  if (event.key === 'Escape' || (event.key === 'F4' && !event.altKey) || (event.altKey && event.key === 'ArrowUp')) {
    event.preventDefault()
    event.stopPropagation()
    close(true)
    return
  }
  if (event.key === 'Tab') {
    close(true)
    return
  }
  if (event.key === 'ArrowDown') {
    event.preventDefault()
    const next = nextEnabledIndex(activeIndex.value, 1)
    if (next !== activeIndex.value) {
      activeIndex.value = next
      scrollOptionIntoView(next)
    }
    return
  }
  if (event.key === 'ArrowUp') {
    event.preventDefault()
    const next = nextEnabledIndex(activeIndex.value, -1)
    if (next !== activeIndex.value) {
      activeIndex.value = next
      scrollOptionIntoView(next)
    }
    return
  }
  if (event.key === 'Home') {
    event.preventDefault()
    const first = firstEnabledIndex()
    if (first >= 0) {
      activeIndex.value = first
      scrollOptionIntoView(first)
    }
    return
  }
  if (event.key === 'End') {
    event.preventDefault()
    const last = lastEnabledIndex()
    if (last >= 0) {
      activeIndex.value = last
      scrollOptionIntoView(last)
    }
    return
  }
  if (event.key === 'Enter' || event.key === ' ') {
    event.preventDefault()
    choose(activeIndex.value)
  }
}

watch(() => props.disabled, disabled => {
  if (disabled) close(false)
})

onUnmounted(() => {
  closeWithoutFocus()
})
</script>

<template>
  <select v-if="platform === 'darwin'" v-model="nativeValue" :disabled="disabled" :aria-label="ariaLabel" :aria-labelledby="ariaLabelledby">
    <option v-for="item in options" :key="String(item.value)" :value="item.value" :disabled="item.disabled">
      {{ item.label }}
    </option>
  </select>
  <button
    v-else
    ref="trigger"
    type="button"
    class="select-trigger"
    role="combobox"
    aria-haspopup="listbox"
    :aria-expanded="open"
    :aria-controls="open ? listId : undefined"
    :aria-label="ariaLabel"
    :aria-labelledby="ariaLabelledby"
    :disabled="disabled"
    @click="toggle"
    @keydown="onTriggerKeydown"
  >
    <span ref="labelEl" class="select-label">
      {{ currentLabel }}
      <span class="select-measure" aria-hidden="true">{{ options.map(item => item.label).join('\n') }}</span>
    </span>
    <span class="select-chevron" aria-hidden="true">
      <svg width="16" height="16" viewBox="0 0 16 16">
        <path d="m3 6 5 5 5-5" />
      </svg>
    </span>
  </button>
  <Teleport :to="teleportTarget" :disabled="teleportDisabled">
    <Transition name="combo" @before-leave="el => el.setAttribute('inert', '')">
      <div
        v-if="open"
        :id="listId"
        ref="panel"
        role="listbox"
        :aria-activedescendant="listId + '-' + activeIndex"
        class="select-popup"
        :class="{ ready: positioned, keyboard: keyboardNavigation }"
        :style="popupStyle"
        tabindex="-1"
        :aria-label="ariaLabel"
        :aria-labelledby="ariaLabelledby"
        @click.stop
        @pointermove="keyboardNavigation = false"
        @keydown="onListKeydown"
      >
        <button
          v-for="(item, index) in options"
          :key="String(item.value)"
          type="button"
          role="option"
          :id="listId + '-' + index"
          tabindex="-1"
          class="select-option"
          :class="{ selected: index === selectedIndex, active: index === activeIndex }"
          :aria-selected="index === selectedIndex"
          :disabled="item.disabled"
          @pointermove="!item.disabled && (activeIndex = index)"
          @click="choose(index)"
        >
          <span class="select-option-label">{{ item.label }}</span>
        </button>
      </div>
    </Transition>
  </Teleport>
</template>
