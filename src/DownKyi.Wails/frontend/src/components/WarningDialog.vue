<script setup lang="ts">
import { nextTick, onBeforeUnmount, onMounted, ref } from 'vue'

import { DesktopService } from '../../bindings/downkyinext.local/app'

const props = defineProps<{
  platform: string, title: string, message: string, target?: string, confirmLabel: string, cancelLabel?: string,
  informational?: boolean, alternative?: string, busy?: boolean
}>()
const emit = defineEmits<{ cancel: [], confirm: [], alternative: [] }>()
const dialog = ref<HTMLDialogElement>()
const web = ref(props.platform !== 'darwin')
let disposed = false
onMounted(async () => {
  if (!web.value) {
    const message = [props.target, props.message].filter(Boolean).join('\n\n')
    const result = await DesktopService.ConfirmAction(
      props.title, message, props.confirmLabel, props.cancelLabel ?? '取消',
      props.alternative ?? '', !!props.informational,
    ).catch(() => -2)
    if (disposed) return
    if (result === 1) return emit('confirm')
    if (result === 2) return emit('alternative')
    if (result !== -2) return emit('cancel')
    web.value = true
    await nextTick()
  }
  dialog.value?.showModal()
})
onBeforeUnmount(() => {
  disposed = true
  dialog.value?.close()
})
</script>

<template>
  <dialog v-if="web" ref="dialog" role="alertdialog" aria-labelledby="warning-title" aria-describedby="warning-detail"
    :class="{ informational, extended: alternative }" @cancel.prevent="!busy && emit('cancel')" @keydown.esc.stop>
    <h2 id="warning-title">{{ title }}</h2>
    <div id="warning-detail">
      <strong v-if="target" :title="target">{{ target }}</strong>
      <p>{{ message }}</p>
    </div>
    <div class="warning-actions" :class="{ windows: platform === 'windows' }">
      <button :class="informational ? 'primary' : 'danger'" :disabled="busy" @click="emit('confirm')">{{ confirmLabel }}</button>
      <button v-if="alternative" :disabled="busy" @click="emit('alternative')">{{ alternative }}</button>
      <button autofocus :disabled="busy" @click="emit('cancel')">{{ cancelLabel ?? '取消' }}</button>
    </div>
  </dialog>
</template>

<style scoped>
dialog[open] {
  display: grid;
  justify-items: start;
  gap: 10px;
  width: min(340px, 92vw);
  padding: 22px 20px 20px;
  color: var(--text);
  background: var(--surface);
  border: 1px solid var(--border);
  border-radius: 20px;
  box-shadow: inset 0 1px #fff2, 0 16px 52px #0004;
  text-align: left;
  overscroll-behavior: none;
}
dialog::backdrop { background: #0003; }
@supports (backdrop-filter: blur(1px)) {
  dialog[open] {
    background: color-mix(in srgb, var(--surface) 78%, transparent);
    backdrop-filter: blur(26px) saturate(155%);
  }
}
@media (prefers-reduced-transparency: reduce), (forced-colors: active) {
  dialog[open] { background: var(--surface); backdrop-filter: none; }
}
h2, p { margin: 0; }
h2 { font-size: 16px; font-weight: 600; }
#warning-detail { min-width: 0; max-width: 100%; overflow-wrap: anywhere; -webkit-user-select: text; user-select: text; }
strong { display: block; overflow: hidden; white-space: nowrap; text-overflow: ellipsis; margin-bottom: 6px; font-weight: 500; }
p { color: var(--muted); line-height: 1.55; text-wrap: balance; }
.warning-actions { display: grid; grid-template-columns: 1fr 1fr; gap: 10px; width: 100%; margin-top: 7px; }
[data-platform='darwin'] dialog:not(.extended) .warning-actions button[autofocus] { order: -1; }
button { min-height: 30px; border-radius: 8px; font-size: 13px; }
button[autofocus], button.danger { color: white; font-weight: 550; }
button[autofocus] { background: #5e6169; }
button[autofocus]:hover:not(:disabled) { background: #53565e; }
button[autofocus]:active:not(:disabled) { background: #484b52; }
button.danger { background: #c7212b; }
button.danger:hover:not(:disabled) { background: #b41c25; }
button.danger:active:not(:disabled) { background: #a1161f; }
[data-platform='windows'] dialog[open] {
  width: min(296px, calc(100vw - 48px));
  padding: 18px 20px 0;
  gap: 8px;
  border-radius: 8px;
  border: 1px solid var(--win-ctrl-border);
  background: var(--task-fill);
  backdrop-filter: none;
  box-shadow: 0 16px 36px rgba(0, 0, 0, 0.28), 0 2px 8px rgba(0, 0, 0, 0.14);
}
[data-platform='windows'] dialog::backdrop { background: rgba(0, 0, 0, 0.34); }
[data-platform='windows'] h2 { font-size: 16px; line-height: 1.35; font-weight: 600; }
[data-platform='windows'] strong { font-size: 13px; color: var(--text); margin-bottom: 4px; }
[data-platform='windows'] p { color: var(--muted); font-size: 13px; line-height: 1.5; text-wrap: wrap; }
.warning-actions.windows {
  width: calc(100% + 40px);
  margin: 14px -20px 0;
  padding: 14px 20px;
  gap: 8px;
  border-top: 1px solid var(--divider);
  background: var(--surface);
  border-radius: 0 0 7px 7px;
}
.warning-actions.windows button {
  min-height: 30px;
  padding: 3px 12px;
  border: 1px solid transparent;
  border-radius: 4px;
  font-size: 13px;
  font-weight: 500;
}
.warning-actions.windows button.danger { background: #c42b1c; }
.warning-actions.windows button.danger:hover:not(:disabled) { background: #b12518; }
.warning-actions.windows button.danger:active:not(:disabled) { background: #9c2014; }
.warning-actions.windows button[autofocus] { background: #5a5d64; }
.warning-actions.windows button[autofocus]:hover:not(:disabled) { background: #4e5158; }
.warning-actions.windows button[autofocus]:active:not(:disabled) { background: #43464c; }
dialog[open].informational { width: min(366px, calc(100vw - 48px)); }
dialog[open].extended { width: min(436px, calc(100vw - 48px)); }
.extended .warning-actions { grid-template-columns: 1fr 1.3fr 1fr; }
.informational button.primary { background: var(--accent); color: var(--accent-fg, white); }
.informational button.primary:hover:enabled { background: var(--accent-hover, var(--accent)); }
.informational button.primary:active:enabled { background: var(--accent-active, var(--accent)); }
.informational .warning-actions button:not(.primary) { background: var(--control); color: var(--text); }
.informational .warning-actions button:not(.primary):hover:enabled { background: var(--hover); }
.informational button:focus-visible { outline: 2px solid var(--text); outline-offset: 1px; }
@media (prefers-reduced-motion: no-preference) {
  [data-platform='windows'] dialog[open] {
    animation: win-dialog-in 167ms cubic-bezier(0.1, 0.9, 0.2, 1);
  }
  [data-platform='windows'] dialog[open]::backdrop {
    animation: win-backdrop-in 150ms ease-out;
  }
}
@keyframes win-dialog-in {
  from { opacity: 0; transform: scale(1.04); }
  to { opacity: 1; transform: scale(1); }
}
@keyframes win-backdrop-in {
  from { opacity: 0; }
  to { opacity: 1; }
}
@media (forced-colors: active) {
  .warning-actions button { border-color: ButtonText; }
  .warning-actions button.danger,
  .warning-actions.windows button.danger { background: ButtonFace; color: ButtonText; }
  .warning-actions button[autofocus],
  .warning-actions.windows button[autofocus] { background: Highlight; color: HighlightText; }
}
</style>
