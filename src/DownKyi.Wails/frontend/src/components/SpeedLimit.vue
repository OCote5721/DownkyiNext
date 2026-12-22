<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import SettingNumber from './SettingNumber.vue'

const props = defineProps<{
  label: string
  modelValue: number
  maxKiB?: number
  active: boolean
  resetKey: number
}>()
const emit = defineEmits<{ 'update:modelValue': [value: number], change: [] }>()

// The queue displays decimal MB/s. Preserve the integer KiB/s used by saved
// settings and Aria2, and only convert back after an explicit edit.
function toKiB(mb: number) {
  return Math.round(mb * 1_000_000 / 1024)
}

function toMB(kib: number) {
  const mb = kib * 1024 / 1_000_000
  // Prefer short values when they map back to the very same KiB/s.
  const short = Number(mb.toFixed(2))
  return toKiB(short) === kib ? short : Number(mb.toFixed(3))
}

const maximum = computed(() => props.maxKiB === undefined ? undefined : toMB(props.maxKiB))

// Keep the entered precision across steps, even when a KiB/s round trip
// would turn 0.533 MB/s into 0.534 MB/s.
const displayed = ref(toMB(props.modelValue))
watch(() => props.modelValue, kib => {
  if (toKiB(displayed.value) !== kib) displayed.value = toMB(kib)
})

function update(mb: number) {
  displayed.value = mb
  const kib = toKiB(mb)
  if (kib === props.modelValue) return
  emit('update:modelValue', kib)
  emit('change')
}
</script>

<template>
  <SettingNumber :label="label + '（MB/s，0 为不限）'" :model-value="displayed"
    :min="0" :max="maximum" :increment="0.5" :decimals="3" automatic="不限"
    :active="active" :reset-key="resetKey" @update:model-value="update" />
</template>
