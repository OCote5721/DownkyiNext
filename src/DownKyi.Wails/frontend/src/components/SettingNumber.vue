<script setup lang="ts">
import { ref } from 'vue'
import SettingStatus from './SettingStatus.vue'

const props = defineProps<{ label: string, modelValue: number, min: number, max?: number }>()
const emit = defineEmits<{ 'update:modelValue': [value: number], change: [] }>()
const draft = ref<string>()
const warning = ref<string>()

function edit(event: Event) {
  draft.value = (event.target as HTMLInputElement).value
  warning.value = undefined
}

function commit(event: Event) {
  if (draft.value === undefined) return
  const input = event.target as HTMLInputElement
  const value = input.valueAsNumber
  draft.value = undefined
  if (!input.validity.valid || !Number.isSafeInteger(value)) {
    const range = props.max === undefined ? '非负整数' : `${props.min} 到 ${props.max} 之间的整数`
    warning.value = `请输入${range}，已恢复为 ${props.modelValue}。`
    input.value = String(props.modelValue)
    return
  }
  if (value !== props.modelValue) {
    emit('update:modelValue', value)
    emit('change')
  }
}
</script>

<template>
  <label class="setting-row">{{ label }}
    <input type="number" :min="min" :max="max" step="1" required
      :value="draft ?? modelValue" @input="edit" @change="commit" @blur="commit" />
  </label>
  <SettingStatus v-if="warning" :status="{ error: true, message: warning }" />
</template>
