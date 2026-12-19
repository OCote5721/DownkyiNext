<script setup lang="ts">
import { inject, onMounted, onBeforeUnmount, ref, type Ref } from 'vue'
import { DesktopService } from '../../bindings/downkyinext.local/app'
import { messageOf } from '../format'

const emit = defineEmits<{ close: [] }>()
const platform = inject<Ref<string>>('platform')
const dialog = ref<HTMLDialogElement>()
const image = ref('')
const message = ref('')
const retry = ref(false)
let timer: ReturnType<typeof setTimeout> | undefined
let current: ReturnType<typeof DesktopService.StartLogin> | ReturnType<typeof DesktopService.PollLogin> | undefined
let closed = false

function failed(error: unknown) {
  if (closed) return
  image.value = ''
  message.value = messageOf(error)
  retry.value = true
}

async function start() {
  retry.value = false
  message.value = '正在获取二维码…'
  try {
    current = DesktopService.StartLogin()
    const qr = await current
    if (closed) return
    image.value = qr.image
    message.value = '打开哔哩哔哩 App 扫码'
    timer = setTimeout(() => poll(qr.key), 900)
  } catch (error) { failed(error) }
}

async function poll(key: string) {
  if (closed) return
  try {
    current = DesktopService.PollLogin(key)
    const result = await current
    if (closed) return
    if (result.code === 0) return emit('close')
    if (result.code === 86038) return failed('二维码已过期，请刷新后重试。')
    if (result.code === 86090) message.value = '已扫码，请在手机上确认'
    timer = setTimeout(() => poll(key), 1100)
  } catch (error) { failed(error) }
}

onMounted(() => { dialog.value?.showModal(); void start() })
onBeforeUnmount(() => {
  closed = true
  dialog.value?.close()
  clearTimeout(timer)
  current?.cancel()
})
</script>

<template>
  <dialog ref="dialog" aria-labelledby="login-title" @cancel.prevent="emit('close')">
    <h2 id="login-title">扫码登录 B 站</h2>
    <div class="qr-preview">
      <img v-if="image" :src="image" alt="B 站登录二维码" />
      <span v-else-if="retry" class="lookup-error-icon" aria-hidden="true">!</span>
      <span v-else class="loading-icon" aria-hidden="true" />
    </div>
    <p role="status">{{ message }}</p>
    <div class="login-actions" :class="{ windows: platform === 'windows' }">
      <button v-if="retry" class="primary" @click="start">刷新二维码</button>
      <button autofocus @click="emit('close')">关闭</button>
    </div>
  </dialog>
</template>

<style scoped>
dialog[open] {
  display: grid;
  justify-items: center;
  gap: 14px;
  width: min(360px, 94vw);
  padding: 24px;
  background: var(--surface);
  color: var(--text);
  border: 1px solid var(--border);
  border-radius: 20px;
  box-shadow: 0 16px 52px #0004;
}
dialog::backdrop { background: #0003; }
h2, p { margin: 0; text-align: center; }
h2 { font-size: 17px; }
p { overflow-wrap: anywhere; -webkit-user-select: text; user-select: text; }
.qr-preview {
  display: grid;
  place-items: center;
  width: clamp(156px, 100vh - 175px, 202px);
  aspect-ratio: 1;
  border-radius: 8px;
  background: var(--panel);
  color: var(--muted);
  text-align: center;
}
img { width: 100%; height: 100%; padding: 10px; border-radius: 8px; background: white; image-rendering: pixelated; }
.login-actions { display: flex; gap: 8px; }
button { min-width: 72px; }
[data-platform='windows'] dialog[open] {
  width: min(352px, calc(100vw - 48px));
  padding: 20px 24px 0;
  gap: 12px;
  border-radius: 8px;
  border: 1px solid var(--win-ctrl-border);
  background: var(--task-fill);
  box-shadow: 0 16px 36px rgba(0, 0, 0, 0.28), 0 2px 8px rgba(0, 0, 0, 0.14);
}
[data-platform='windows'] dialog::backdrop { background: rgba(0, 0, 0, 0.34); }
[data-platform='windows'] h2 {
  width: 100%;
  text-align: left;
  font-size: 18px;
  line-height: 24px;
  font-weight: 600;
}
[data-platform='windows'] p {
  font-size: 13px;
  line-height: 18px;
  color: var(--muted);
}
[data-platform='windows'] .qr-preview {
  border: 1px solid var(--border);
  border-radius: 8px;
}
.login-actions.windows {
  width: calc(100% + 48px);
  margin: 8px -24px 0;
  padding: 14px 24px;
  justify-content: flex-end;
  border-top: 1px solid var(--divider);
  background: var(--surface);
  border-radius: 0 0 7px 7px;
}
.login-actions.windows button {
  min-width: 88px;
  min-height: 32px;
  padding: 4px 14px;
  border-radius: 4px;
  font-size: 14px;
  line-height: 20px;
  background: var(--control);
  color: var(--text);
  border: 1px solid var(--win-ctrl-border);
  border-top-color: var(--win-ctrl-top);
  border-bottom-color: var(--win-ctrl-bottom);
}
.login-actions.windows button:hover:not(:disabled) { background: var(--hover); }
.login-actions.windows button:active:not(:disabled) { background: var(--control-pressed); }
.login-actions.windows button.primary {
  background: var(--accent);
  color: var(--accent-fg);
  border-color: transparent;
  font-weight: 500;
}
.login-actions.windows button.primary:hover:not(:disabled) { background: var(--accent-hover); }
.login-actions.windows button.primary:active:not(:disabled) { background: var(--accent-active); }
.login-actions.windows button:focus-visible { outline: 2px solid var(--text); outline-offset: 1px; }
@media (prefers-reduced-motion: no-preference) {
  [data-platform='darwin'] dialog[open] {
    animation: mac-dialog-in 160ms cubic-bezier(.2, .8, .2, 1);
  }
  [data-platform='darwin'] dialog[open]::backdrop {
    animation: win-backdrop-in 140ms ease-out;
  }
  [data-platform='windows'] dialog[open] {
    animation: win-dialog-in 167ms cubic-bezier(0.1, 0.9, 0.2, 1);
  }
  [data-platform='windows'] dialog[open]::backdrop {
    animation: win-backdrop-in 150ms ease-out;
  }
}
@keyframes mac-dialog-in {
  from { opacity: 0; transform: scale(.97); }
  to { opacity: 1; transform: scale(1); }
}
@keyframes win-dialog-in {
  from { opacity: 0; transform: scale(1.04); }
  to { opacity: 1; transform: scale(1); }
}
@keyframes win-backdrop-in {
  from { opacity: 0; }
  to { opacity: 1; }
}
@media (max-height: 390px) {
  dialog[open] { gap: 10px; padding-block: 16px; }
  [data-platform='windows'] dialog[open] { padding: 16px 20px 0; }
  .login-actions.windows { width: calc(100% + 40px); margin: 4px -20px 0; padding: 12px 20px; }
}
@media (forced-colors: active) {
  .login-actions.windows button { border-color: ButtonText; }
  .login-actions.windows button.primary { background: Highlight; color: HighlightText; }
}
</style>
