<script setup lang="ts">
import { onMounted, onUnmounted, ref, watch } from 'vue'
import { trashPath } from './actionIcons'
import { claimFlyout, flyoutPosition, releaseFlyout } from './flyout'
type MenuItem = { title: string, icon: string, disabled?: boolean, divider?: boolean, destructive?: boolean }

const props = defineProps<{ anchor: HTMLButtonElement, items: MenuItem[] }>()
const emit = defineEmits<{ choose: [index: number], close: [] }>()
const panel = ref<HTMLDivElement>()
const icons: Record<string, string> = {
  account: 'M16 7a4 4 0 1 1-8 0 4 4 0 0 1 8 0M4 21v-2a6 6 0 0 1 6-6h4a6 6 0 0 1 6 6v2Z',
  toolbox: 'M3 7h18v13H3zM8 7V4h8v3M3 12h18M9 11v3h6v-3',
  quit: 'M12 2v10M6 5a9 9 0 1 0 12 0',
  folder: 'M2 5h7l2 2h11v12H2z',
  trash: trashPath,
  paperclip: 'M20 11 11 20a5 5 0 0 1-7-7L14 3a3.5 3.5 0 0 1 5 5L9 18a2 2 0 0 1-3-3l9-9',
  'checkmark.circle': 'M21.5 12a9.5 9.5 0 1 1-19 0 9.5 9.5 0 1 1 19 0M7.5 12l3 3 6-6',
  'xmark.circle': 'M21.5 12a9.5 9.5 0 1 1-19 0 9.5 9.5 0 1 1 19 0M9 9l6 6m0-6-6 6',
  copy: 'M9 9h10v11H9zM5 15H4a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1h10a1 1 0 0 1 1 1v1',
}

function close() { emit('close') }
// Keep keyboard navigation inside the menu when a live update disables the
// focused command. Don't transfer Enter to a different (possibly destructive) item.
watch(() => props.items, (items, previous) => {
  const el = panel.value
  if (!el || !el.contains(document.activeElement)) return
  const index = Array.from(el.querySelectorAll('button')).findIndex(button => button === document.activeElement)
  if (index >= 0 && (!items[index] || items[index].disabled || items[index].title !== previous[index]?.title)) {
    el.focus({ preventScroll: true })
  }
})
function outside(event: PointerEvent) {
  const node = event.target as Node
  if (!panel.value?.contains(node) && !props.anchor.contains(node)) close()
}
function keyboard(event: KeyboardEvent) {
  if (event.key === 'Tab' || event.key === 'Escape') {
    props.anchor.focus({ preventScroll: true })
    close()
    return
  }
  if (!['ArrowUp', 'ArrowDown', 'Home', 'End'].includes(event.key)) return
  event.preventDefault()
  const buttons = Array.from(panel.value!.querySelectorAll<HTMLButtonElement>('button:enabled'))
  if (!buttons.length) return
  const current = buttons.indexOf(document.activeElement as HTMLButtonElement)
  const next = event.key === 'Home' ? 0 : event.key === 'End' || current < 0 && event.key === 'ArrowUp' ? buttons.length - 1
    : (current + (event.key === 'ArrowUp' ? -1 : 1) + buttons.length) % buttons.length
  buttons[next].focus()
}

onMounted(() => {
  claimFlyout(close)
  const el = panel.value!
  const bounds = props.anchor.getBoundingClientRect()
  const below = window.innerHeight - bounds.bottom - 12
  const above = bounds.top - 12
  const up = el.offsetHeight > below && above > below
  el.style.maxHeight = Math.max(80, Math.min(340, up ? above : below)) + 'px'
  el.style.left = flyoutPosition(bounds.right - el.offsetWidth, el.offsetWidth, window.innerWidth, 6) + 'px'
  const top = up ? bounds.top - el.offsetHeight - 5 : bounds.bottom + 5
  el.style.top = flyoutPosition(top, el.offsetHeight, window.innerHeight, 6) + 'px'
  const first = el.querySelector<HTMLButtonElement>('button:enabled') ?? el
  first.focus({ preventScroll: true })
  document.addEventListener('pointerdown', outside, true)
  window.addEventListener('blur', close)
  window.addEventListener('resize', close)
})
onUnmounted(() => {
  releaseFlyout(close)
  document.removeEventListener('pointerdown', outside, true)
  window.removeEventListener('blur', close)
  window.removeEventListener('resize', close)
})
</script>

<template>
  <div ref="panel" role="menu" class="action-menu" tabindex="-1" :aria-label="anchor.title" @click.stop @keydown="keyboard">
    <template v-for="(item, index) in items" :key="index">
      <hr v-if="item.divider" />
      <button role="menuitem" tabindex="-1" :disabled="item.disabled" :title="item.title"
        :class="{ destructive: item.destructive }" @click="emit('choose', index)">
        <svg width="16" height="16" viewBox="0 0 24 24" aria-hidden="true"><path :d="icons[item.icon]" /></svg>
        <span>{{ item.title }}</span>
      </button>
    </template>
  </div>
</template>

<style scoped>
.action-menu {
  --wails-draggable: no-drag;
  position: fixed;
  z-index: 6;
  width: max-content;
  min-width: 188px;
  max-width: min(330px, 76vw);
  overflow: auto;
  overscroll-behavior: contain;
  padding: 5px;
  border: 1px solid color-mix(in srgb, var(--text) 15%, transparent);
  border-radius: 15px;
  background: var(--panel);
  box-shadow: inset 0 1px #fff2, 0 10px 30px #0002, 0 2px 6px #0001;
}
@supports (backdrop-filter: blur(1px)) {
  .action-menu {
    background: color-mix(in srgb, var(--panel) 78%, transparent);
    backdrop-filter: blur(24px) saturate(165%);
  }
}
@media (prefers-reduced-transparency: reduce) {
  .action-menu { background: var(--panel); backdrop-filter: none; }
}
button {
  display: flex;
  width: 100%;
  align-items: center;
  gap: 9px;
  min-height: 30px;
  background: transparent;
  border-radius: 9px;
  font-size: 13px;
}
svg { flex: none; fill: none; stroke: currentColor; stroke-width: 1.65; stroke-linejoin: round; stroke-linecap: round; }
span { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.destructive { color: var(--danger); }
button:hover:not(:disabled), button:focus-visible { background: var(--accent); color: white; outline: none; }
hr { border: 0; height: 1px; background: color-mix(in srgb, var(--text) 14%, transparent); margin: 4px 7px; }
[data-platform='windows'] .action-menu {
  background: var(--flyout-fill, var(--panel));
  border-color: var(--win-ctrl-border);
  backdrop-filter: var(--flyout-filter, none);
  border-radius: 8px;
  padding: 4px;
  box-shadow: var(--win-flyout-shadow);
}
[data-platform='windows'] button { border-radius: 4px; min-height: 32px; font-size: 14px; line-height: 20px; padding: 4px 10px; }
[data-platform='windows'] button:is(:hover, :focus-visible):not(:disabled) {
  background: color-mix(in srgb, var(--text) 8%, transparent);
  color: var(--text);
}
[data-platform='windows'] button.destructive:not(:disabled) { color: var(--danger); }
[data-platform='windows'] button:focus-visible { outline: 1px solid currentColor; outline-offset: -1px; }
@media (prefers-reduced-motion: no-preference) {
  [data-platform='windows'] .action-menu {
    animation: win-flyout-in 120ms cubic-bezier(0.1, 0.9, 0.2, 1);
  }
}
@keyframes win-flyout-in {
  from { opacity: 0; transform: translateY(-4px) scale(0.985); }
  to { opacity: 1; transform: none; }
}
@media (forced-colors: active) {
  [data-platform='windows'] .action-menu { border-color: CanvasText; background: Canvas; }
  [data-platform='windows'] hr { border-top: 1px solid CanvasText; }
  [data-platform='windows'] button:is(:hover, :focus-visible):not(:disabled) {
    outline: 2px solid Highlight;
    outline-offset: -2px;
  }
}
</style>
