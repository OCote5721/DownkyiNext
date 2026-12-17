<script setup lang="ts">
defineProps<{ status?: { message: string, error?: boolean, pending?: boolean } }>()
</script>

<template>
  <div v-if="status" class="setting-row field-status" role="status"
    :class="status.pending ? 'muted' : status.error ? 'failure' : 'success'">
    <span v-if="!status.pending" class="symbol" aria-hidden="true">{{ status.error ? '×' : '✓' }}</span>
    {{ status.message }}
  </div>
</template>

<style scoped>
.field-status { justify-content: flex-start; gap: 6px; overflow-wrap: anywhere; -webkit-user-select: text; user-select: text; }
.success { color: var(--success); }
.failure { color: var(--field-error); }
.symbol {
  display: grid;
  place-items: center;
  flex: none;
  width: 14px;
  height: 14px;
  border-radius: 50%;
  background: var(--success);
  color: white;
  font: bold 11px/1 system-ui;
}
.failure .symbol { background: var(--field-error); color: var(--panel); font-size: 14px; }
</style>
