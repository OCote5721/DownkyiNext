<script setup lang="ts">
defineProps<{ label: string, disabled?: boolean, title?: string }>()
const checked = defineModel<boolean>({ required: true })
const emit = defineEmits<{ change: [] }>()
</script>

<template>
  <div class="setting-row check-row" :title="title">
    <label>
      <input type="checkbox" v-model="checked" :disabled="disabled" @change="emit('change')" />
      <span>{{ label }}</span>
    </label>
  </div>
</template>
