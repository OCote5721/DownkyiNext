<script setup lang="ts">
import { inject, type Ref } from 'vue'
const platform = inject<Ref<string>>('platform')
defineProps<{ title: string }>()
defineEmits<{ back: [] }>()
</script>

<template>
  <header class="auxiliary-header">
    <button type="button" class="back-button" @click="$emit('back')">
      <svg width="15" height="15" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.9"
        stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
        <path :d="platform === 'windows' ? 'M11 4.5 5.5 10 11 15.5M6 10h9.5' : 'M13 3 6 10l7 7'" />
      </svg>返回
    </button>
    <h1>{{ title }}</h1>
  </header>
</template>

<style scoped>
[data-platform='darwin'] .auxiliary-header {
  display: grid;
  grid-template-columns: 1fr auto 1fr;
  min-height: 30px;
}
[data-platform='darwin'] .auxiliary-header h1 { font-size: 15px; font-weight: 600; }
[data-platform='darwin'] .back-button {
  display: inline-flex;
  align-items: center;
  gap: 2px;
  justify-self: start;
  padding: 3px 8px 3px 4px;
  color: var(--link);
  background: transparent;
  font-size: 13px;
}
[data-platform='darwin'] .back-button:hover { background: var(--hover); }
</style>
