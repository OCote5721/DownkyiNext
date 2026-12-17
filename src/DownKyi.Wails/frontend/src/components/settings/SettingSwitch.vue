<script setup lang="ts">
import { inject, type Ref } from 'vue'
import { useFluentToggle } from './useFluentToggle'

const platform = inject<Ref<string>>('platform')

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

const { labelId, fluentEl, onNativeChange, onFluentChange } = useFluentToggle(props, next => {
  emit('update:modelValue', next)
  emit('change', next)
})
</script>

<template>
  <div
    v-if="useFluent"
    class="setting-row fluent-row fluent-switch-row"
    :class="{ disabled }"
    :title="title"
  >
    <span :id="labelId" class="setting-label">{{ label }}</span>
    <fluent-switch
      ref="fluentEl"
      :disabled.attr="disabled ? '' : null"
      :aria-labelledby="labelId"
      @click.stop
      @change="onFluentChange"
    />
  </div>
  <component v-else :is="platform === 'windows' ? 'div' : 'label'" class="setting-row" :title="title">
    <span :id="labelId">{{ label }}</span>
    <input type="checkbox" :aria-labelledby="labelId" :checked="modelValue" :disabled="disabled" @change="onNativeChange" />
  </component>
</template>
