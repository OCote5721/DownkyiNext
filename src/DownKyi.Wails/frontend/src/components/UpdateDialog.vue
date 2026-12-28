<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref } from 'vue'
import { Browser, Events } from '@wailsio/runtime'
import { DesktopService } from '../../bindings/downkyinext.local/app'
import type { Updates } from '../useUpdates'
import { messageOf } from '../format'

const props = defineProps<{ updates: Updates, platform: string }>()
const dialog = ref<HTMLDialogElement>()
const windows = computed(() => props.platform === 'windows')
const packages = props.updates.packages
const full = (name: string) => name.endsWith('-full.zip')
const selected = ref(packages.find(p => full(p.name)) ?? packages[0])
const busy = ref(false)
const saved = ref(false)
const installing = ref(false)
const exporting = ref(false)
const ready = computed(() => saved.value && props.updates.installable)
const error = ref('')
const canceling = ref(false)
const received = ref(0)
const total = ref(0)
const verifying = ref(false)
const mb = (bytes: number) => (bytes / 1_000_000).toFixed(1) + ' MB'

const web = ref(props.platform !== 'darwin')
onMounted(async () => {
  if (!web.value) {
    try {
      if (await DesktopService.PresentUpdate(props.updates.tag)) return props.updates.close()
    } catch (err) {
      error.value = messageOf(err)
    }
    web.value = true
    await nextTick()
  }
  dialog.value?.showModal()
})
onBeforeUnmount(() => dialog.value?.close())

async function showRelease() {
  try {
    await Browser.OpenURL('https://github.com/OCote5721/DownkyiNext/releases/tag/' + encodeURIComponent(props.updates.tag))
  } catch { error.value = '无法打开 GitHub 发布页，请检查默认浏览器。' }
}

async function download() {
  if (!selected.value || busy.value) return
  error.value = ''
  received.value = 0
  total.value = selected.value.size
  verifying.value = canceling.value = false
  busy.value = true
  const off = Events.On('updates:progress', ({ data }) => {
    received.value = data.received
    total.value = data.total
    verifying.value = data.verifying
  })
  try {
    saved.value = await DesktopService.DownloadUpdate(props.updates.tag, selected.value.name)
  } catch (err) {
    error.value = messageOf(err)
  } finally {
    off()
    busy.value = false
  }
}

async function install() {
  if (busy.value || exporting.value) return
  error.value = ''
  canceling.value = false
  busy.value = installing.value = true
  try { await DesktopService.InstallUpdate() }
  catch (err) { error.value = messageOf(err) }
  finally { busy.value = installing.value = false }
}

async function exportZip() {
  if (busy.value || exporting.value) return
  exporting.value = true
  error.value = ''
  try { if (await DesktopService.ExportUpdate()) await reveal() }
  catch (err) { error.value = messageOf(err) }
  finally { exporting.value = false }
}

async function cancel() {
  if (exporting.value) return
  if (!busy.value) return props.updates.close()
  if (canceling.value) return
  canceling.value = true
  try { await DesktopService.CancelUpdateDownload() }
  catch (err) { error.value = messageOf(err); canceling.value = false }
}

async function reveal() {
  try { await DesktopService.RevealUpdate(); props.updates.close() }
  catch (err) { error.value = messageOf(err) }
}
</script>

<template>
  <dialog v-if="web" ref="dialog" aria-labelledby="update-title" @cancel.prevent="cancel" @keydown.esc.stop>
    <section>
      <h2 id="update-title">{{ ready ? (installing ? '正在准备安装' : '更新已就绪') : saved ? '更新包已下载' : (updates.preview ? '更新测试 ' : '发现新版本 ') + updates.tag }}</h2>
      <p v-if="updates.preview" class="test">{{ saved ? '测试已完成。请勿安装或覆盖当前程序。' : '本次将下载已发布的旧版，仅用于测试。' }}</p>
      <template v-if="ready">
        <template v-if="installing">
          <progress />
          <p role="status">{{ canceling ? '正在取消…' : '等待任务结束并校验更新包…' }}</p>
        </template>
        <template v-else>
          <p>已通过 SHA-256 校验。安装会等待下载和工具箱任务结束，保存队列后重启应用。</p>
          <p v-if="windows && selected && full(selected.name)" class="muted">将替换程序目录下随包提供的 FFmpeg、FFprobe 和配套文件。</p>
          <button class="text-link" :disabled="exporting" @click="exportZip">另存 ZIP…</button>
        </template>
      </template>
      <template v-else-if="saved">
        <p role="status">已通过 SHA-256 校验。</p>
        <strong v-if="updates.preview">正式更新时的操作示例</strong>
        <ol v-if="windows">
          <li>右击系统托盘中的 DownKyi Next，选择「退出」。</li>
          <li>完整解压 ZIP 到原程序目录，选择替换同名文件。</li>
          <li>重新运行 DownKyiNext.exe。</li>
        </ol>
        <ol v-else>
          <li>按住 ⌘Q 退出 DownKyi Next。</li>
          <li>解压 ZIP，用新版应用替换原应用后重新打开。</li>
        </ol>
        <p class="muted">默认位置的设置、登录状态和下载记录会保留。</p>
      </template>
      <template v-else>
        <div v-if="packages.length > 1" class="choices" role="group" aria-label="Windows x64 更新包">
          <button v-for="pkg in packages" :key="pkg.name" :disabled="busy"
            :aria-pressed="selected?.name === pkg.name" @click="selected = pkg; error = ''">
            {{ full(pkg.name) ? '完整版 · 含 FFmpeg' : '标准版' }}
          </button>
        </div>
        <p v-if="selected" class="name">{{ selected.name }}</p>
        <p v-else class="muted">未找到适用于本机且附有 SHA-256 的更新包，请前往 GitHub 查看。</p>
        <template v-if="busy">
          <progress :value="total > 0 ? received : undefined" :max="total > 0 ? total : 1" />
          <p class="muted" role="status">{{ canceling ? '正在取消…' : verifying ? '正在校验 SHA-256…' :
            received ? mb(received) + (total > 0 ? ' / ' + mb(total) : '') : '正在准备下载…' }}</p>
        </template>
        <p v-else-if="selected" class="muted">{{ selected.size ? mb(selected.size) + ' · ' : '' }}下载后自动校验 SHA-256{{ updates.installable ? '，安装前会再次确认。' : updates.preview ? '。' : '，需手动安装。' }}</p>
        <button v-if="selected && !busy" class="text-link" @click="showRelease">查看 GitHub 发布页 ↗</button>
      </template>
      <p v-if="error" class="failure" role="alert">{{ error }}</p>
    </section>
    <footer>
      <button v-if="ready && !busy" class="primary" :disabled="exporting" @click="install">安装并重启</button>
      <button v-else-if="saved && !busy" class="primary" @click="reveal">打开所在文件夹</button>
      <button v-else-if="!selected" class="primary" @click="showRelease">前往 GitHub</button>
      <button v-else-if="!busy" class="primary" @click="download">下载更新包</button>
      <button autofocus :disabled="exporting || (busy && canceling)" @click="cancel">{{ installing ? '取消安装' : ready ? '稍后' : busy ? '取消下载' : saved ? '关闭' : '稍后' }}</button>
    </footer>
  </dialog>
</template>

<style scoped>
dialog {
  width: min(410px, calc(100vw - 48px));
  max-height: calc(100vh - 40px);
  padding: 0;
  color: var(--text);
  background: var(--surface);
  border: 1px solid var(--border);
  border-radius: 20px;
  box-shadow: inset 0 1px #fff2, 0 16px 52px #0004;
  overscroll-behavior: contain;
}
dialog::backdrop { background: #0003; }
@media (prefers-reduced-transparency: no-preference) {
  [data-platform='darwin'] dialog {
    background: color-mix(in srgb, var(--surface) 82%, transparent);
    backdrop-filter: blur(26px) saturate(155%);
  }
}
section { display: grid; gap: 10px; padding: 20px; overflow-wrap: anywhere; }
h2, p, ol { margin: 0; }
h2 { font-size: 16px; font-weight: 600; }
p, ol, strong { font-size: 13px; line-height: 1.55; }
ol { padding-left: 1.5em; }
.name { user-select: text; -webkit-user-select: text; }
.failure { color: var(--field-error); }
.test { color: var(--accent); font-weight: 550; }
.text-link { justify-self: start; }
progress { width: 100%; height: 8px; accent-color: var(--accent); }
.choices, footer { display: flex; gap: 8px; }
.choices button { flex: 1; }
.choices button[aria-pressed=true] { color: var(--accent); box-shadow: inset 0 0 0 1px var(--accent); }
footer { justify-content: flex-start; flex-direction: row-reverse; padding: 0 20px 18px; }
footer button, .choices button { min-width: 82px; min-height: 30px; border-radius: 8px; padding: 4px 12px; }
button.primary { background: var(--accent); color: var(--accent-fg, white); }
button.primary:hover { background: var(--accent-hover, var(--accent)); }
[data-platform='windows'] dialog { border-radius: 8px; background: var(--task-fill); border-color: var(--win-ctrl-border); }
[data-platform='windows'] dialog::backdrop { background: #0005; }
[data-platform='windows'] footer { flex-direction: row; padding: 14px 20px; border-top: 1px solid var(--divider); background: var(--surface); }
[data-platform='windows'] footer button, [data-platform='windows'] .choices button { flex: 1; border-radius: 4px; }
</style>
