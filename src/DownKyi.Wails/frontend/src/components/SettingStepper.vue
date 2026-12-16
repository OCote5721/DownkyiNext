<script setup lang="ts">
import { computed } from 'vue'

const props = defineProps<{ label: string, modelValue: number, min: number, max: number, automatic?: string }>()
const emit = defineEmits<{ 'update:modelValue': [value: number], change: [] }>()
const value = computed(() => Math.min(props.max, Math.max(props.min, props.modelValue)))

function step(delta: number) {
  emit('update:modelValue', value.value + delta)
  emit('change')
}
</script>

<template>
  <div class="setting-row">
    <span>{{ label }}</span>
    <div class="stepper" role="group" :aria-label="label">
      <output aria-live="polite">{{ value === 0 && automatic ? automatic : value }}</output>
      <div class="stepper-buttons">
        <button class="step-up" type="button" :aria-label="`增加${label}`" :disabled="value >= max" @click="step(1)" />
        <button class="step-down" type="button" :aria-label="`减少${label}`" :disabled="value <= min" @click="step(-1)" />
      </div>
    </div>
  </div>
</template>
