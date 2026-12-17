<script setup lang="ts">
import { inject, type Ref } from 'vue'
import { queueIcons } from './actionIcons'

const platform = inject<Ref<string>>('platform')
defineProps<{ label: string, icon: keyof typeof queueIcons }>()
</script>

<template>
  <button type="button" class="queue-action" :aria-label="label" :title="label">
    <svg v-if="platform === 'windows'" width="16" height="16" viewBox="0 0 24 24"
      fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round"
      :stroke-width="icon === 'more' ? 3.5 : icon === 'pause' ? 2.5 : 1.8" aria-hidden="true">
      <path :d="queueIcons[icon]" />
    </svg>
    <span v-else-if="icon === 'open'" class="queue-icon" :data-icon="icon" aria-hidden="true">↗</span>
    <span v-else class="queue-icon" :data-icon="icon" aria-hidden="true" />
  </button>
</template>
