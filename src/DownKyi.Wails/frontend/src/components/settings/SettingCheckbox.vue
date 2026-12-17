<script setup lang="ts">
import { useFluentToggle } from './useFluentToggle'

const props = withDefaults(defineProps<{
  modelValue: boolean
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
  'update:modelValue': [value: boolean]
  change: [value: boolean]
}>()

const { labelId, fluentEl, onNativeChange, onFluentChange, onRowClick } = useFluentToggle(props, next => {
  emit('update:modelValue', next)
  emit('change', next)
})
</script>

<template>
  <div
    v-if="useFluent"
    class="setting-row check-row fluent-row fluent-check-row"
    :class="{ disabled }"
    :title="title"
    @click="onRowClick"
  >
    <fluent-checkbox
      ref="fluentEl"
      :disabled.attr="disabled ? '' : null"
      :aria-labelledby="labelId"
      @click.stop
      @change="onFluentChange"
    />
    <span :id="labelId" class="setting-label">{{ label }}</span>
  </div>
  <label v-else class="setting-row check-row" :title="title">
    {{ label }}
    <input type="checkbox" :checked="modelValue" :disabled="disabled" @change="onNativeChange" />
  </label>
</template>
