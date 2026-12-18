<script setup lang="ts">
import { computed, onMounted, ref, useId, watch } from 'vue'
import type { FluentTextInputElement } from '../../fluent/elements'

const props = withDefaults(defineProps<{
  modelValue: string
  label: string
  placeholder?: string
  title?: string
  inputTitle?: string
  type?: 'text' | 'password'
  autocomplete?: string
  spellcheck?: boolean
  disabled?: boolean
  pathField?: boolean
  trim?: boolean
  useFluent?: boolean
}>(), {
  placeholder: undefined,
  title: undefined,
  inputTitle: undefined,
  type: 'text',
  autocomplete: undefined,
  spellcheck: undefined,
  disabled: false,
  pathField: false,
  trim: false,
  useFluent: false,
})

const emit = defineEmits<{
  'update:modelValue': [value: string]
  input: [value: string]
  change: [value: string]
  focus: [event: FocusEvent]
  blur: [event: FocusEvent]
}>()

const labelId = useId()
const fluentEl = ref<FluentTextInputElement>()
const nativeEl = ref<HTMLInputElement>()
const composing = ref(false)
const focused = ref(false)
// The overlay shortens only the display. The editor keeps its real value and caret.
const pathPreview = computed(() => {
  if (!props.pathField || props.type !== 'text') return
  const text = props.modelValue || props.placeholder || ''
  const prefix = text.match(/^(?:[a-z]:[\\/](?:[^\\/]{1,14}[\\/])?|[\\/]{1,2}[^\\/]+[\\/])/i)?.[0]
  if (!prefix || prefix.length === text.length) return
  return { prefix, tail: text.slice(prefix.length) }
})
let dirtyInSession = false
let lastCommitted = props.modelValue

function normalize(raw: string): string {
  return props.trim ? raw.trim() : raw
}

function readValue(target: EventTarget | null): string {
  if (!target) return ''
  if (target instanceof HTMLInputElement) return target.value
  return (target as FluentTextInputElement).value ?? ''
}

function writeElementValue(target: FluentTextInputElement | HTMLInputElement | undefined, next: string) {
  if (!target) return
  if (target instanceof HTMLInputElement) {
    if (target.value !== next) target.value = next
    return
  }
  if ((target.value ?? '') !== next) {
    target.value = next
  }
}

function syncFluentControlMeta() {
  const el = fluentEl.value
  if (!el) return
  const disabled = Boolean(props.disabled)
  el.toggleAttribute('disabled', disabled)
  if (Boolean(el.disabled) !== disabled) {
    el.disabled = disabled
  }
  const control = el.control ?? el.shadowRoot?.querySelector('input')
  if (control instanceof HTMLInputElement) {
    control.disabled = disabled
    control.setAttribute('aria-label', props.label)
    if (props.inputTitle) control.title = props.inputTitle
    else control.removeAttribute('title')
  }
}

function syncExternalValue() {
  if (composing.value) return
  // Never programmatically assign `value` while the user is actively editing:
  // Fluent's value setter resets `committedValue`, which would swallow the upcoming `change` event on Tab/blur.
  if (focused.value && dirtyInSession) return
  writeElementValue(fluentEl.value, props.modelValue)
  writeElementValue(nativeEl.value, props.modelValue)
}

function commitValue(target: EventTarget | null) {
  if (composing.value) return
  const raw = readValue(target)
  const next = normalize(raw)
  dirtyInSession = false
  if (props.trim && raw !== next && target) {
    writeElementValue(target as FluentTextInputElement | HTMLInputElement, next)
  }
  if (next !== props.modelValue) {
    emit('update:modelValue', next)
  }
  if (next !== lastCommitted) {
    lastCommitted = next
    emit('change', next)
  }
  queueMicrotask(() => {
    if (!dirtyInSession && !composing.value) {
      syncExternalValue()
      lastCommitted = props.modelValue
    }
  })
}

function onCompositionStart() {
  composing.value = true
  dirtyInSession = true
}

function onCompositionEnd(event: CompositionEvent) {
  composing.value = false
  dirtyInSession = true
  const raw = readValue(event.currentTarget)
  emit('input', raw)
  const next = normalize(raw)
  if (next !== props.modelValue) {
    emit('update:modelValue', next)
  }
}

function onInput(event: Event) {
  dirtyInSession = true
  const raw = readValue(event.currentTarget)
  emit('input', raw)
  if (composing.value || (event instanceof InputEvent && event.isComposing)) return
  const next = normalize(raw)
  if (next !== props.modelValue) {
    emit('update:modelValue', next)
  }
}

function onChange(event: Event) {
  if (composing.value) return
  commitValue(event.currentTarget)
}

function onFocus(event: FocusEvent) {
  focused.value = true
  dirtyInSession = false
  emit('focus', event)
}

function onBlur(event: FocusEvent) {
  const hadEdit = dirtyInSession
  composing.value = false
  // Commit before emitting blur so draft-backed fields (e.g. download directory / naming pattern) do not clear first.
  if (hadEdit) {
    commitValue(event.currentTarget)
  }
  focused.value = false
  emit('blur', event)
  queueMicrotask(() => {
    if (!focused.value && !composing.value) {
      syncExternalValue()
      lastCommitted = props.modelValue
    }
  })
}

function focusInput() {
  if (props.disabled) return
  const el = fluentEl.value
  if (!el) return
  ;(el.control ?? el).focus()
}

watch(() => props.modelValue, value => {
  if (!focused.value || !dirtyInSession) {
    lastCommitted = value
  }
  syncExternalValue()
}, { flush: 'post' })

watch([() => props.label, () => props.inputTitle, () => props.disabled, () => props.useFluent, fluentEl, nativeEl], () => {
  syncExternalValue()
  syncFluentControlMeta()
  queueMicrotask(syncFluentControlMeta)
}, { flush: 'post' })

onMounted(() => {
  syncExternalValue()
  syncFluentControlMeta()
  queueMicrotask(() => {
    syncExternalValue()
    syncFluentControlMeta()
  })
})
</script>

<template>
  <component :is="useFluent ? 'div' : 'label'" class="setting-row text-setting"
    :class="{ 'fluent-row fluent-text-row': useFluent, 'path-setting': pathPreview, disabled }" :title="title">
    <span :id="labelId" class="setting-label" @click="focusInput">{{ label }}</span>
    <fluent-text-input
      v-if="useFluent"
      ref="fluentEl"
      :class="{ 'path-field': pathField }"
      :placeholder="placeholder"
      :title="inputTitle"
      :type="type"
      :autocomplete="autocomplete"
      :spellcheck="spellcheck"
      :disabled.attr="disabled ? '' : null"
      :aria-labelledby="labelId"
      @compositionstart="onCompositionStart"
      @compositionend="onCompositionEnd"
      @input="onInput"
      @change="onChange"
      @focus="onFocus"
      @blur="onBlur"
    />
    <input
      v-else
      ref="nativeEl"
      :class="{ 'path-field': pathField }"
      :placeholder="placeholder"
      :title="inputTitle"
      :type="type"
      :autocomplete="autocomplete"
      :spellcheck="spellcheck"
      :disabled="disabled"
      @compositionstart="onCompositionStart"
      @compositionend="onCompositionEnd"
      @input="onInput"
      @change="onChange"
      @focus="onFocus"
      @blur="onBlur"
    />
    <span v-if="pathPreview" class="path-preview" :class="{ muted: !modelValue }" aria-hidden="true">
      <span>{{ pathPreview.prefix }}</span><span dir="rtl"><bdi dir="ltr">{{ pathPreview.tail }}</bdi></span>
    </span>
  </component>
</template>
