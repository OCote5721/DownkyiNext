<script setup lang="ts">
import { computed } from 'vue'

const props = defineProps<{ path: string }>()
// Keep the root visible. Only the tail shrinks, clipping from its left edge.
const prefix = computed(() => {
  const root = props.path.match(/^(?:[a-z]:[\\/](?:[^\\/]{1,14}[\\/])?|[\\/]{1,2}[^\\/]+[\\/])/i)?.[0]
  return root && root.length < props.path.length ? root : ''
})
</script>

<template>
  <span class="path-label" :title="path">
    <span v-if="prefix">{{ prefix }}</span><span dir="rtl"><bdi dir="ltr">{{ path.slice(prefix.length) }}</bdi></span>
  </span>
</template>

<style scoped>
.path-label { display: flex; min-width: 0; max-width: 100%; white-space: pre; }
.path-label > span { overflow: hidden; text-overflow: ellipsis; }
.path-label > span:first-child:not(:only-child) { flex: none; max-width: 38%; }
</style>
