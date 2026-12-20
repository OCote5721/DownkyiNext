<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref } from 'vue'
import { Events } from '@wailsio/runtime'

type State = { theme: string, font: string, count: number, translucent?: boolean }
const state = ref<State>({ theme: 'system', font: '', count: 0, translucent: false })
const items = [
  { id: 'show', label: '显示主窗口', icon: 'M4 3.5h12a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2v-9a2 2 0 0 1 2-2ZM2 7.5h16' },
  { id: 'queue', label: '下载队列', icon: 'M10 2v11m-4-4 4 4 4-4M3 13v2a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-2' },
  { id: 'settings', label: '设置', icon: 'M8 2h4l.6 2 1.6.9 2-.4 2 3.5-1.5 1.5v1.3l1.5 1.5-2 3.4-2.1-.5-1.5.9L12 18H8l-.6-1.9-1.6-.9-2 .5-2-3.4 1.5-1.5V9.5L1.8 8l2-3.5 2 .4L7.4 4ZM13 10a3 3 0 1 1-6 0 3 3 0 1 1 6 0Z' },
  { id: 'quit', label: '退出 DownKyi Next', icon: 'M10 2v8M5.6 4.7a7 7 0 1 0 8.8 0' },
]
const family = computed(() => {
  const name = state.value.font
  if (name === 'noto-sans-sc') return '"Noto Sans SC", "Noto Sans CJK SC", var(--system)'
  if (name.startsWith('family:')) return '"' + CSS.escape(name.slice(7)) + '", var(--system)'
  return 'var(--system)'
})
const menu = ref<HTMLElement>()
const current = ref(-1)
const send = (id: string) => void Events.Emit('tray:action', id)
function onKey(e: KeyboardEvent) {
  const n = items.length
  const i = current.value
  switch (e.key) {
    case 'Escape': case 'Tab': send('dismiss'); break
    case 'Home': current.value = 0; break
    case 'End': current.value = n - 1; break
    case 'ArrowDown': current.value = (i + 1) % n; break
    case 'ArrowUp': current.value = i < 0 ? n - 1 : (i + n - 1) % n; break
    case 'Enter': case ' ':
      if (i >= 0 && !e.repeat) send(items[i].id)
      break
    default: return
  }
  e.preventDefault()
}
const off = [
  Events.On('tray:state', e => { state.value = e.data as State }),
  Events.On('tray:open', e => {
    state.value = e.data as State
    current.value = -1
    menu.value?.focus()
  }),
]
onMounted(() => {
  window.addEventListener('keydown', onKey)
  void Events.Emit('tray:ready', true)
})
onUnmounted(() => {
  window.removeEventListener('keydown', onKey)
  off.forEach(stop => stop())
})
</script>

<template>
  <div ref="menu" class="tray" role="menu" aria-label="DownKyi Next" tabindex="-1"
    :aria-activedescendant="items[current]?.id" :data-theme="state.theme"
    :data-translucent="state.translucent ? '1' : undefined" :style="{ fontFamily: family }"
    @contextmenu.prevent @pointermove="current = -1">
    <template v-for="(item, i) in items" :key="item.id">
      <div v-if="item.id === 'quit'" role="separator"></div>
      <button :id="item.id" role="menuitem" tabindex="-1" :class="{ active: current === i }"
        @mousedown.prevent @click="send(item.id)">
        <svg viewBox="0 0 20 20" aria-hidden="true"><path :d="item.icon" /></svg>
        {{ item.label }}
        <span v-if="item.id === 'queue' && state.count" class="count">{{ state.count }}</span>
      </button>
    </template>
  </div>
</template>

<style>
html, body, #app { background: transparent; }
.tray {
  --system: 'Segoe UI Variable Text', 'Segoe UI', 'Microsoft YaHei UI', sans-serif;
  --tray-solid: #f9f9f9;
  --tray-translucent: rgb(249 249 249 / 88%);
  --tray-border: rgb(0 0 0 / 8%);
  --tray-badge-bg: rgb(0 95 184 / 12%);
  --tray-badge-fg: #005fb8;
  color-scheme: light dark;
  height: 100%;
  padding: 5px;
  outline: none;
  background: var(--tray-solid);
  box-shadow: inset 0 0 0 1px var(--tray-border);
  color: #1b1b1b;
  font-size: 14px;
}
.tray[data-theme='light'] { color-scheme: light; }
.tray[data-theme='dark'] {
  color-scheme: dark;
  --tray-solid: #2c2c2c;
  --tray-translucent: rgb(43 43 43 / 88%);
  --tray-border: rgb(255 255 255 / 9%);
  --tray-badge-bg: rgb(96 205 255 / 16%);
  --tray-badge-fg: #60cdff;
  color: #fafafa;
}
@media (prefers-color-scheme: dark) {
  .tray:not([data-theme='light']) {
    --tray-solid: #2c2c2c;
    --tray-translucent: rgb(43 43 43 / 88%);
    --tray-border: rgb(255 255 255 / 9%);
    --tray-badge-bg: rgb(96 205 255 / 16%);
    --tray-badge-fg: #60cdff;
    color: #fafafa;
  }
}
@media (forced-colors: none) and (prefers-reduced-transparency: no-preference) {
  .tray[data-translucent='1'] {
    background: var(--tray-translucent);
    box-shadow: none;
  }
}
.tray button {
  font-size: inherit;
  display: flex;
  align-items: center;
  width: 100%;
  height: 32px;
  gap: 12px;
  padding: 0 11px;
  background: transparent;
  border: none;
  border-radius: 4px;
  white-space: nowrap;
  outline: none;
}
.tray svg { width: 16px; height: 16px; fill: none; stroke: currentColor; stroke-width: 1.5; stroke-linecap: round; stroke-linejoin: round; }
.tray button .count {
  margin-left: auto;
  min-width: 20px;
  height: 18px;
  padding: 0 6px;
  border-radius: 999px;
  background: var(--tray-badge-bg);
  color: var(--tray-badge-fg);
  font-size: 12px;
  font-weight: 600;
  line-height: 18px;
  text-align: center;
  font-variant-numeric: tabular-nums;
}
.tray [role='separator'] { height: 1px; margin: 4px 7px 5px; background: currentColor; opacity: .12; }
.tray button.active, .tray:not([aria-activedescendant]) button:hover:not(:disabled) { background: color-mix(in srgb, currentColor 7%, transparent); }
.tray button:active:not(:disabled) { opacity: .7; }
@media (forced-colors: active) {
  .tray[data-theme] { background: Canvas; color: CanvasText; box-shadow: inset 0 0 0 1px CanvasText; }
  .tray button .count { background: transparent; color: inherit; border: 1px solid currentColor; line-height: 16px; }
  .tray button:is(.active, :hover) { outline: 2px solid Highlight; outline-offset: -2px; }
}
</style>
