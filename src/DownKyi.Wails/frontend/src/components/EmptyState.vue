<script setup lang="ts">
import { inject, type Ref } from 'vue'

defineProps<{ page: 'download' | 'queue' }>()
const platform = inject<Ref<string>>('platform')
</script>

<template>
  <div class="empty empty-state">
    <span v-if="page === 'download' && platform !== 'windows'" class="link-icon" aria-hidden="true" />
    <svg v-else width="36" height="36" viewBox="0 0 36 36" fill="none" stroke="currentColor" stroke-width="2"
      stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <path v-if="page === 'download'" d="M15 12l5-5a6.36 6.36 0 0 1 9 9l-5 5M12 15l-5 5a6.36 6.36 0 0 0 9 9l5-5M12 24l12-12" />
      <path v-else d="M18 4v17m-7-7 7 7 7-7M5 21v6a4 4 0 0 0 4 4h18a4 4 0 0 0 4-4v-6" />
    </svg>
    <template v-if="platform === 'windows'">
      <strong>{{ page === 'download' ? '粘贴链接开始下载' : '暂无下载任务' }}</strong>
      <span>{{ page === 'download' ? '支持 B 站视频、番剧和课程链接' : '在「下载」页选择分集后，可在这里查看进度' }}</span>
    </template>
    <span v-else>{{ page === 'download' ? '粘贴视频、番剧或课程链接开始下载' : '加入下载的分集会显示在这里' }}</span>
  </div>
</template>

<style scoped>
[data-platform='windows'] .empty-state { gap: 6px; line-height: 20px; }
[data-platform='windows'] .empty-state svg { margin-bottom: 6px; color: var(--accent); }
[data-platform='windows'] .empty-state strong { font-size: 16px; line-height: 22px; font-weight: 600; color: var(--text); }
</style>
