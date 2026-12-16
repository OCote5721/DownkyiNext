<script setup lang="ts">
import { ref, watch } from 'vue'
import { DesktopService } from '../../bindings/downkyinext.local/app'

const props = defineProps<{ pattern: string, content: string, container: string }>()
const name = ref('')
watch(() => [props.pattern, props.content, props.container], ([pattern, content, container], _, onCleanup) => {
  let stale = false
  const timer = setTimeout(async () => {
    try {
      const result = await DesktopService.PreviewName(pattern, content, container)
      if (!stale) name.value = result
    } catch {
      if (!stale) name.value = '暂时无法生成预览'
    }
  }, 120)
  onCleanup(() => { stale = true; clearTimeout(timer) })
}, { immediate: true })
</script>

<template>
  <div class="setting-row name-preview">
    <span class="muted">{{ content === 'attachments' ? '附件基础名示例' : '文件名示例' }}</span>
    <output>{{ name || '…' }}</output>
  </div>
</template>

<style scoped>
span { flex: none; }
output { text-align: right; -webkit-user-select: text; user-select: text; overflow-wrap: anywhere; }
</style>
