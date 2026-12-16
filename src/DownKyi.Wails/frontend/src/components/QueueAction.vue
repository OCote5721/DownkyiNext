<script setup lang="ts">
defineProps<{ label: string, icon: 'pause' | 'play' | 'cancel' | 'trash' | 'open' | 'more' }>()
</script>

<template>
  <button type="button" class="queue-action" :aria-label="label" :title="label">
    <span v-if="icon === 'open'" class="queue-icon" :data-icon="icon" aria-hidden="true">↗</span>
    <span v-else class="queue-icon" :data-icon="icon" aria-hidden="true" />
  </button>
</template>
