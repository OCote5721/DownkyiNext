<script setup lang="ts" generic="T extends string | number | boolean">
import { useId } from 'vue'
import SelectMenu, { type SelectOption } from '../SelectMenu.vue'

defineProps<{
  modelValue: T
  options: ReadonlyArray<SelectOption<T>>
  label: string
  disabled?: boolean
  title?: string
}>()

const emit = defineEmits<{
  'update:modelValue': [value: T]
  change: [value: T]
}>()

const labelId = useId()
</script>

<template>
  <div class="setting-row" :title="title">
    <span :id="labelId" class="setting-label">{{ label }}</span>
    <SelectMenu
      :model-value="modelValue"
      :options="options"
      :disabled="disabled"
      :aria-labelledby="labelId"
      @update:model-value="emit('update:modelValue', $event)"
      @change="emit('change', $event)"
    />
  </div>
</template>
