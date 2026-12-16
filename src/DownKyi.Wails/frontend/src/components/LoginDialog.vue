<script setup lang="ts">
import { onMounted, onBeforeUnmount, ref } from 'vue'
import { DesktopService } from '../../bindings/downkyinext.local/app'
import { messageOf } from '../format'

const emit = defineEmits<{ close: [] }>()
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
    <div class="login-actions">
      <button autofocus @click="emit('close')">关闭</button>
      <button v-if="retry" class="primary" @click="start">刷新二维码</button>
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
@media (max-height: 390px) {
  dialog[open] { gap: 10px; padding-block: 16px; }
}
</style>
