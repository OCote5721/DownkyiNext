<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import SettingStatus from './SettingStatus.vue'

const props = withDefaults(defineProps<{
  label: string
  modelValue: number
  min: number
  max?: number
  increment?: number
  decimals?: number
  automatic?: string
  disabled?: boolean
  active?: boolean
  resetKey?: number
}>(), {
  increment: 1,
  decimals: 0,
  active: true,
  resetKey: 0,
})
const emit = defineEmits<{ 'update:modelValue': [value: number], change: [] }>()
const draft = ref<string>()
const warning = ref<string>()

watch([() => props.modelValue, () => props.resetKey], () => {
  draft.value = undefined
  warning.value = undefined
})
watch(() => props.active, active => {
  if (!active) {
    draft.value = undefined
    warning.value = undefined
  }
})

function edit(event: Event) {
  draft.value = (event.target as HTMLInputElement).value
  warning.value = undefined
}

// Keep the field stable when an automatic label switches to its numeric value.
const fieldWidth = computed(() => {
  const digits = props.max === undefined ? 8 : props.max.toFixed(props.decimals).length
  return `max(54px, calc(${digits}ch + 26px), calc(${props.automatic?.length ?? 0}em + 20px))`
})

const editor = ref<HTMLInputElement>()
const focused = ref(false)
const limit = computed(() => props.max ?? Number.MAX_SAFE_INTEGER / 10 ** props.decimals)
function valid(value: number) {
  return Number.isFinite(value) && value >= props.min && value <= limit.value &&
    value === Number(value.toFixed(props.decimals))
}
const current = computed(() => {
  const value = draft.value === undefined ? props.modelValue : Number(draft.value)
  return draft.value !== '' && valid(value)
    ? value : props.modelValue
})

function step(delta: number) {
  const candidate = Number((current.value + delta * props.increment).toFixed(props.decimals))
  const next = Math.max(props.min, Math.min(limit.value, candidate))
  draft.value = undefined
  warning.value = undefined
  update(next)
}

function commit(event: Event) {
  if (draft.value === undefined) return
  const input = event.target as HTMLInputElement
  const value = input.valueAsNumber
  draft.value = undefined
  if (!input.validity.valid || !valid(value)) {
    const range = props.max === undefined
      ? (props.min === 0 ? '非负' : '正') : `${props.min} 到 ${props.max} 之间的`
    const kind = props.decimals ? `数，最多 ${props.decimals} 位小数` : '整数'
    warning.value = `请输入${range}${kind}，已恢复为 ${props.modelValue}。`
    input.value = String(props.modelValue)
    return
  }
  update(value)
}

function update(value: number) {
  if (value !== props.modelValue) {
    emit('update:modelValue', value)
    emit('change')
  }
}
</script>

<template>
  <div class="setting-row">
    <span>{{ label }}</span>
    <div class="stepper" :style="{ '--number-width': fieldWidth }" role="group" :aria-label="label">
      <input ref="editor" type="number" :disabled="disabled" :aria-label="label" :min="min" :max="max" :step="decimals ? 'any' : 1" required
        :value="draft ?? modelValue" :aria-valuetext="modelValue === 0 && !focused ? automatic : undefined"
        @focus="focused = true" @input="edit" @change="commit" @blur="focused = false; commit($event)"
        @keydown.up.prevent="step(1)" @keydown.down.prevent="step(-1)" @keydown.enter.prevent="editor?.blur()" />
      <span v-if="automatic && !focused && modelValue === 0" class="automatic" aria-hidden="true">{{ automatic }}</span>
      <div class="stepper-buttons" @mousedown.prevent>
        <button class="step-down" type="button" :aria-label="`减少${label}`" :disabled="disabled || current <= min" @click="step(-1)" />
        <button class="step-up" type="button" :aria-label="`增加${label}`" :disabled="disabled || current >= limit" @click="step(1)" />
      </div>
    </div>
  </div>
  <SettingStatus v-if="warning" :status="{ error: true, message: warning }" />
</template>
