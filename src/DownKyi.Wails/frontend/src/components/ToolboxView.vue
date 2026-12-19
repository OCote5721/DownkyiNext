<script setup lang="ts">
import { computed, inject, onMounted, onUnmounted, ref, watch, type Ref } from 'vue'
import { Clipboard, Events } from '@wailsio/runtime'
import type { SubtitleTrack, ToolFFmpegStatus, ToolQueueSnapshot } from '../../bindings/downkyinext.local/app/models'
import { DesktopService } from '../../bindings/downkyinext.local/app'
import { messageOf } from '../format'
import ActionMenu from './ActionMenu.vue'
import AuxiliaryHeader from './AuxiliaryHeader.vue'
import PathLabel from './PathLabel.vue'
import SelectMenu from './SelectMenu.vue'
import SettingNumber from './SettingNumber.vue'
import SettingStatus from './SettingStatus.vue'

type MediaAction = 'audio' | 'video' | 'subtitle' | 'mux'

const actionOptions = [
  { value: 'audio', label: '提取音频' },
  { value: 'video', label: '提取视频' },
  { value: 'subtitle', label: '提取字幕' },
  { value: 'mux', label: '混流' },
] as const

const containerOptions = [
  { value: 'mkv', label: 'MKV' },
  { value: 'mp4', label: 'MP4' },
] as const

const platform = inject<Ref<string>>('platform')
const props = defineProps<{ ffmpegPath: string }>()
const emit = defineEmits<{ back: [], 'open-settings': [] }>()

// Query tools (independent from FFmpeg media processing)
const id = ref('')
const hash = ref('')
const idResult = ref('')
const hashCandidates = ref<string[]>([])
const hashEmpty = ref(false)
const convertError = ref('')
const lookupError = ref('')
const convertBusy = ref(false)
const lookupBusy = ref(false)
const copied = ref<'convert' | 'lookup' | ''>('')
let copyTimer: ReturnType<typeof setTimeout> | undefined
const hashCopyButton = ref<HTMLButtonElement>()
const hashMenuOpen = ref(false)
const hashMenuItems = computed(() => hashCandidates.value.map(uid => ({ title: uid, icon: 'copy' })))
const hashDisplay = computed(() => hashCandidates.value.join('、'))

watch(id, () => {
  idResult.value = ''
  convertError.value = ''
  if (copied.value === 'convert') copied.value = ''
})
watch(hash, () => {
  hashCandidates.value = []
  hashEmpty.value = false
  lookupError.value = ''
  hashMenuOpen.value = false
  if (copied.value === 'lookup') copied.value = ''
})

async function copyText(text: string, kind: 'convert' | 'lookup') {
  if (!text) return
  try {
    await Clipboard.SetText(text)
  } catch {
    try { await navigator.clipboard?.writeText(text) } catch { return }
  }
  copied.value = kind
  clearTimeout(copyTimer)
  copyTimer = setTimeout(() => { if (copied.value === kind) copied.value = '' }, 1500)
}

function handleHashCopy() {
  if (hashCandidates.value.length === 1) {
    void copyText(hashCandidates.value[0], 'lookup')
    return
  }
  if (hashCandidates.value.length > 1) {
    hashMenuOpen.value = !hashMenuOpen.value
  }
}

function chooseHashCandidate(index: number) {
  const uid = hashCandidates.value[index]
  hashMenuOpen.value = false
  if (uid) void copyText(uid, 'lookup')
}

async function convert() {
  const value = id.value.trim()
  if (!value || convertBusy.value) return
  convertError.value = ''
  convertBusy.value = true
  try {
    idResult.value = await DesktopService.ConvertID(value)
  } catch (err) {
    idResult.value = ''
    convertError.value = messageOf(err)
  } finally {
    convertBusy.value = false
  }
}

async function senders() {
  const value = hash.value.trim()
  if (!value || lookupBusy.value) return
  lookupError.value = ''
  hashMenuOpen.value = false
  lookupBusy.value = true
  try {
    const matches = (await DesktopService.FindSenders(value) ?? []).map(item => String(item))
    hashCandidates.value = matches
    hashEmpty.value = matches.length === 0
  } catch (err) {
    hashCandidates.value = []
    hashEmpty.value = false
    lookupError.value = messageOf(err)
  } finally {
    lookupBusy.value = false
  }
}

// FFmpeg availability
const ffmpegChecked = ref(false)
const ffmpegStatus = ref<ToolFFmpegStatus>({ available: true, path: '', error: '' })
const mediaLocked = computed(() => ffmpegChecked.value && !ffmpegStatus.value.available)

async function refreshFFmpeg() {
  try {
    ffmpegStatus.value = await DesktopService.CheckToolFFmpeg(props.ffmpegPath)
  } catch (err) {
    ffmpegStatus.value = { available: false, path: '', error: messageOf(err) }
  } finally {
    ffmpegChecked.value = true
  }
}

// Local media processing form
const action = ref<MediaAction>('audio')
const first = ref('')
const second = ref('')
const subtitles = ref<string[]>([])
const container = ref<'mkv' | 'mp4'>('mkv')
const track = ref(0)
const tracks = ref<SubtitleTrack[]>([])
const subtitleFormat = ref<'srt' | 'ass'>('srt')
const probing = ref(false)
const trackNote = ref('')
const picking = ref(false)
const submitError = ref('')
const mediaResult = ref<HTMLElement>()

const queueState = ref<ToolQueueSnapshot>({
  active: false, index: 0, total: 0, queued: 0, lastError: '',
})
const fileManagerLabel = computed(() => platform?.value === 'darwin' ? '在 Finder 中显示' : '在文件管理器中显示')

const trackOptions = computed(() => tracks.value.map(item => ({
  value: item.number,
  label: [item.number + 1, item.language, item.title, item.codec].filter(Boolean).join(' · '),
})))
const selectedTrack = computed(() => tracks.value.find(item => item.number === track.value))
const subtitleBitmap = computed(() => action.value === 'subtitle' && selectedTrack.value?.kind === 'bitmap')
const subtitleFormatOptions = computed(() => {
  const kind = selectedTrack.value?.kind
  if (kind === 'ass') return [{ value: 'ass', label: 'ASS' }, { value: 'srt', label: 'SRT' }]
  if (kind === 'text') return [{ value: 'srt', label: 'SRT' }]
  return [{ value: 'srt', label: 'SRT' }, { value: 'ass', label: 'ASS' }]
})
const hasAssSubtitle = computed(() => subtitles.value.some(path => /\.(?:ass|ssa)$/i.test(path)))
const canProcess = computed(() => {
  if (mediaLocked.value || picking.value || probing.value || !first.value) return false
  if (action.value === 'subtitle' && subtitleBitmap.value) return false
  if (action.value === 'mux' && !second.value && subtitles.value.length === 0) return false
  return true
})
const progressPercent = computed(() => {
  const progress = queueState.value.current?.progress ?? -1
  if (progress < 0) return -1
  return Math.round(Math.min(1, Math.max(0, progress)) * 100)
})
const footerHint = computed(() => {
  if (action.value === 'audio') return '原生流复制，不重编码音频，保留原文件'
  if (action.value === 'video') return '原生流复制，不重编码视频，保留原文件'
  if (action.value === 'subtitle') return '同格式直接复制，ASS 可转为纯文本 SRT'
  if (container.value === 'mp4') {
    return hasAssSubtitle.value
      ? 'MP4 封装会将所选 ASS/SSA 字幕转为纯文本，保留样式请选 MKV'
      : 'MP4 封装会将 ASS/SSA 字幕转为纯文本，保留样式请选 MKV'
  }
  return '无损封装视频与所选音频/多条字幕，保留原文件'
})

watch(selectedTrack, current => {
  if (!current) return
  if (current.kind === 'ass') subtitleFormat.value = 'ass'
  else if (current.kind === 'text') subtitleFormat.value = 'srt'
})

watch([action, first, second, subtitles, container, track, subtitleFormat], () => {
  submitError.value = ''
}, { deep: true })

watch([() => submitError.value, () => queueState.value.lastError, () => queueState.value.lastCompleted?.target], () => {
  mediaResult.value?.scrollIntoView({ block: 'nearest' })
}, { flush: 'post' })

watch([action, first, () => props.ffmpegPath, mediaLocked], async (_, __, onCleanup) => {
  tracks.value = []
  track.value = 0
  trackNote.value = ''
  probing.value = !mediaLocked.value && !!first.value && action.value === 'subtitle'
  if (!probing.value) return
  let current = true
  onCleanup(() => { current = false })
  try {
    const result = await DesktopService.SubtitleTracks(first.value, props.ffmpegPath)
    if (!current) return
    tracks.value = result ?? []
    if (tracks.value.length) {
      const initial = tracks.value[0]
      track.value = initial.number
      if (initial.kind === 'ass') subtitleFormat.value = 'ass'
      else if (initial.kind === 'text') subtitleFormat.value = 'srt'
    } else {
      trackNote.value = '未检测到字幕轨'
    }
  } catch (err) {
    if (current) trackNote.value = messageOf(err)
  } finally {
    if (current) probing.value = false
  }
})

watch(() => props.ffmpegPath, () => { void refreshFFmpeg() })

function addSubtitles(paths: string[]) {
  const existing = new Set(subtitles.value)
  for (const raw of paths) {
    const item = raw.trim()
    if (item && !existing.has(item)) {
      existing.add(item)
      subtitles.value.push(item)
    }
  }
}

function removeSubtitle(index: number) {
  subtitles.value.splice(index, 1)
}

async function chooseFile(slot: 'first' | 'second') {
  if (mediaLocked.value || picking.value) return
  picking.value = true
  submitError.value = ''
  try {
    const kind = slot === 'second' ? 'audio' : (action.value === 'mux' ? 'video' : 'media')
    const path = await DesktopService.ChooseMedia(kind)
    if (path) {
      if (slot === 'second') second.value = path
      else first.value = path
    }
  } catch (err) {
    submitError.value = messageOf(err)
  } finally {
    picking.value = false
  }
}

async function chooseSubtitles() {
  if (mediaLocked.value || picking.value) return
  picking.value = true
  submitError.value = ''
  try {
    const paths = await DesktopService.ChooseSubtitles()
    if (paths?.length) addSubtitles(paths)
  } catch (err) {
    submitError.value = messageOf(err)
  } finally {
    picking.value = false
  }
}

async function enqueueMedia() {
  if (!canProcess.value) return
  picking.value = true
  submitError.value = ''
  try {
    const option = action.value === 'subtitle'
      ? subtitleFormat.value
      : (action.value === 'mux' || action.value === 'video' ? container.value : '')
    const target = await DesktopService.ChooseToolTarget(action.value, first.value, option, props.ffmpegPath)
    if (!target) return
    await DesktopService.EnqueueToolMedia({
      action: action.value,
      first: first.value,
      second: action.value === 'mux' ? second.value : '',
      subtitles: action.value === 'mux' ? [...subtitles.value] : [],
      target,
      ffmpegPath: props.ffmpegPath,
      track: action.value === 'subtitle' ? track.value : 0,
      trackCodec: action.value === 'subtitle' ? (selectedTrack.value?.codec ?? '') : '',
      format: action.value === 'subtitle' ? subtitleFormat.value : '',
      container: action.value === 'mux' || action.value === 'video' ? container.value : '',
    })
    await refreshQueue()
  } catch (err) {
    submitError.value = messageOf(err)
  } finally {
    picking.value = false
  }
}

let snapshotRequest = 0
async function refreshQueue() {
  const request = ++snapshotRequest
  try {
    const snapshot = await DesktopService.ToolQueueSnapshot()
    if (request === snapshotRequest) queueState.value = snapshot
  } catch { /* Keep last known snapshot. */ }
}

async function cancelCurrent() {
  try { await DesktopService.CancelToolCurrent(); await refreshQueue() } catch (err) { submitError.value = messageOf(err) }
}

async function clearQueued() {
  try { await DesktopService.ClearToolQueue(); await refreshQueue() } catch (err) { submitError.value = messageOf(err) }
}

async function dismissError() {
  const message = queueState.value.lastError
  if (!message) return
  try {
    await DesktopService.DismissToolError(message)
    await refreshQueue()
  } catch (err) { submitError.value = messageOf(err) }
}

async function openCompleted(reveal: boolean) {
  const target = queueState.value.lastCompleted?.target
  if (!target) return
  submitError.value = ''
  try {
    await DesktopService.OpenToolResult(target, reveal)
  } catch (err) {
    submitError.value = messageOf(err)
    void refreshQueue()
  }
}

function basename(path: string) {
  const parts = path.split(/[\\/]/)
  return parts[parts.length - 1] || path
}

function onWindowFocus() {
  void refreshFFmpeg()
  void refreshQueue()
}

let stopEvents: Array<() => void> = []
onMounted(() => {
  void refreshFFmpeg()
  void refreshQueue()
  window.addEventListener('focus', onWindowFocus)
  stopEvents = [
    Events.On('toolbox:changed', () => { void refreshQueue() }),
    Events.On('toolbox:files-dropped', ({ data }) => {
      if (mediaLocked.value || !data || typeof data !== 'object') return
      const payload = data as { slot?: string, files?: string[] }
      const files = Array.isArray(payload.files) ? payload.files : []
      if (!files.length) return
      if (payload.slot === 'first') first.value = files[0]
      else if (payload.slot === 'second' && action.value === 'mux') second.value = files[0]
      else if (payload.slot === 'subtitles' && action.value === 'mux') addSubtitles(files)
    }),
  ]
})

onUnmounted(() => {
  clearTimeout(copyTimer)
  window.removeEventListener('focus', onWindowFocus)
  stopEvents.forEach(stop => stop())
})
</script>

<template>
  <section class="auxiliary-page tools-page" tabindex="-1" aria-label="工具箱">
    <AuxiliaryHeader title="工具箱" @back="emit('back')" />

    <section class="tool-block" aria-labelledby="query-title">
      <h2 id="query-title">编号与查询</h2>
      <div class="settings-group">
        <form class="setting-row query-form" @submit.prevent="convert">
          <label for="convert-id">AV/BV 互转</label>
          <input id="convert-id" v-model="id" :disabled="convertBusy" spellcheck="false" placeholder="输入 AV、BV 或视频链接" />
          <button :disabled="!id.trim() || convertBusy">{{ convertBusy ? '转换中…' : '转换' }}</button>
          <p v-if="convertError" class="query-error" role="status">{{ convertError }}</p>
          <div v-else-if="idResult" class="query-result" role="status">
            <pre>{{ idResult }}</pre>
            <button type="button" class="copy-button" @click="copyText(idResult, 'convert')">{{ copied === 'convert' ? '已复制' : '复制' }}</button>
          </div>
        </form>
        <form class="setting-row query-form" @submit.prevent="senders">
          <label for="sender-hash">弹幕 UID 候选</label>
          <input id="sender-hash" v-model="hash" :disabled="lookupBusy" spellcheck="false" placeholder="十六进制哈希" />
          <button :disabled="!hash.trim() || lookupBusy">{{ lookupBusy ? '查询中…' : '查询' }}</button>
          <p v-if="lookupError" class="query-error" role="status">{{ lookupError }}</p>
          <p v-else-if="hashEmpty" class="query-empty muted" role="status">无匹配候选</p>
          <div v-else-if="hashCandidates.length" class="query-result" role="status">
            <pre>{{ hashDisplay }}</pre>
            <button ref="hashCopyButton" type="button" class="copy-button"
              :aria-haspopup="hashCandidates.length > 1 ? 'menu' : undefined"
              :aria-expanded="hashCandidates.length > 1 ? hashMenuOpen : undefined"
              title="选择要复制的 UID"
              @click="handleHashCopy">{{ copied === 'lookup' ? '已复制' : '复制' }}</button>
            <ActionMenu v-if="hashMenuOpen && hashCopyButton && hashCandidates.length > 1"
              :anchor="hashCopyButton" :items="hashMenuItems"
              @choose="chooseHashCandidate" @close="hashMenuOpen = false" />
          </div>
        </form>
      </div>
    </section>

    <section class="tool-block" aria-labelledby="media-title">
      <h2 id="media-title">本地媒体处理</h2>

      <div v-if="mediaLocked" class="ffmpeg-notice" role="status">
        <span>{{ ffmpegStatus.error || '未检测到 FFmpeg，请在设置中指定路径' }}</span>
        <button type="button" @click="emit('open-settings')">前往设置…</button>
      </div>

      <div class="settings-group tools-media-group" :class="{ locked: mediaLocked }">
        <div class="setting-row media-row">
          <span>操作</span>
          <SelectMenu v-model="action" :options="actionOptions" :disabled="mediaLocked || picking" aria-label="操作" />
        </div>

        <div class="setting-row file-row"
          :data-file-drop-target="mediaLocked ? undefined : ''"
          data-tool-drop="first">
          <span>{{ action === 'mux' ? '视频文件' : '媒体文件' }}</span>
          <PathLabel class="value" :class="{ muted: !first }" :path="first || '尚未选择（可拖入文件）'" />
          <div class="file-actions">
            <button v-if="first" type="button" class="clear-button" :disabled="mediaLocked || picking"
              :aria-label="action === 'mux' ? '清空视频文件' : '清空媒体文件'" @click="first = ''">清空</button>
            <button type="button" :disabled="mediaLocked || picking"
              :aria-label="action === 'mux' ? '选择视频文件' : '选择媒体文件'" @click="chooseFile('first')">选择…</button>
          </div>
        </div>

        <div v-if="action === 'video' || action === 'mux'" class="setting-row media-row">
          <span>输出格式</span>
          <SelectMenu v-model="container" :options="containerOptions" :disabled="mediaLocked || picking"
            :aria-label="action === 'mux' ? '混流输出格式' : '视频输出格式'" />
        </div>

        <template v-if="action === 'subtitle'">
          <div v-if="!first || probing || tracks.length" class="setting-row media-row">
            <span>字幕轨</span>
            <span v-if="!first || probing" class="muted" role="status">{{ probing ? '正在读取字幕轨…' : '请先选择媒体文件' }}</span>
            <SelectMenu v-else v-model="track" :options="trackOptions" :disabled="mediaLocked || picking" aria-label="字幕轨" />
          </div>
          <template v-else>
            <SettingNumber v-model="track" label="字幕轨编号（从 0 开始）" :min="0" :disabled="mediaLocked || picking" />
            <p class="track-note muted" role="status">{{ trackNote }}，可手动填写轨道编号。</p>
          </template>
          <div v-if="first && !probing" class="setting-row media-row">
            <span>输出格式</span>
            <span v-if="subtitleBitmap" class="field-error-text" role="status">图形字幕不支持导出为 SRT/ASS</span>
            <div v-else class="format-control">
              <span v-if="selectedTrack?.kind === 'text'" class="format-hint muted">纯文本轨仅导出 SRT</span>
              <SelectMenu v-model="subtitleFormat" :options="subtitleFormatOptions"
                :disabled="mediaLocked || picking || subtitleFormatOptions.length <= 1" aria-label="字幕输出格式" />
            </div>
          </div>
        </template>

        <template v-if="action === 'mux'">
          <div class="setting-row file-row"
            :data-file-drop-target="mediaLocked ? undefined : ''"
            data-tool-drop="second">
            <span>音频文件</span>
            <PathLabel class="value" :class="{ muted: !second }" :path="second || '可选（可拖入文件）'" />
            <div class="file-actions">
              <button v-if="second" type="button" class="clear-button" :disabled="mediaLocked || picking" aria-label="清空音频文件" @click="second = ''">清空</button>
              <button type="button" :disabled="mediaLocked || picking" aria-label="选择音频文件" @click="chooseFile('second')">选择…</button>
            </div>
          </div>
          <div class="setting-row subtitle-mux-row"
            :data-file-drop-target="mediaLocked ? undefined : ''"
            data-tool-drop="subtitles">
            <span>字幕文件</span>
            <span class="muted subtitle-mux-hint">{{ subtitles.length ? `已选 ${subtitles.length} 条（可继续拖入）` : '可选，支持多条（可拖入文件）' }}</span>
            <div class="file-actions">
              <button v-if="subtitles.length" type="button" class="clear-button" :disabled="mediaLocked || picking" aria-label="清空全部字幕文件" @click="subtitles = []">清空</button>
              <button type="button" :disabled="mediaLocked || picking" aria-label="添加字幕文件" @click="chooseSubtitles">添加…</button>
            </div>
            <ul v-if="subtitles.length" class="subtitle-list">
              <li v-for="(item, index) in subtitles" :key="item">
                <PathLabel class="value" :path="item" />
                <button type="button" class="remove-sub" :disabled="mediaLocked || picking" :aria-label="`移除字幕 ${basename(item)}`" @click="removeSubtitle(index)">移除</button>
              </li>
            </ul>
          </div>
        </template>
      </div>

      <div class="media-footer">
        <span class="muted" :class="{ 'mp4-warn': action === 'mux' && container === 'mp4' && hasAssSubtitle }">{{ footerHint }}</span>
        <button type="button" class="primary" :disabled="!canProcess" @click="enqueueMedia">{{ queueState.active ? '加入处理队列…' : '另存处理结果…' }}</button>
      </div>

      <div v-if="queueState.active && queueState.current" class="tool-queue-card" role="status">
        <div class="tool-queue-top">
          <div class="tool-queue-title">
            <strong>{{ queueState.current.label }}</strong>
            <span class="queue-badge">{{ queueState.index }}/{{ queueState.total }}</span>
            <span class="muted queue-filename" :title="queueState.current.target">{{ basename(queueState.current.target) }}</span>
          </div>
          <div class="tool-queue-actions">
            <span class="muted queue-percent">{{ progressPercent >= 0 ? `${progressPercent}%` : '处理中…' }}</span>
            <button type="button" @click="cancelCurrent">取消当前</button>
            <button v-if="queueState.queued > 0" type="button" @click="clearQueued">清空等待（{{ queueState.queued }}）</button>
          </div>
        </div>
        <div class="progress" :class="{ indeterminate: progressPercent < 0 }">
          <span :style="progressPercent >= 0 ? { width: `${progressPercent}%` } : undefined" />
        </div>
      </div>

      <div v-if="submitError || queueState.lastError || queueState.lastCompleted" ref="mediaResult" class="media-result-area">
        <SettingStatus v-if="submitError" :status="{ error: true, message: submitError }" />
        <div v-if="queueState.lastError" class="tool-errors">
          <SettingStatus :status="{ error: true, message: queueState.lastError }" />
          <button type="button" @click="dismissError">关闭提示</button>
        </div>
        <div v-if="queueState.lastCompleted" class="completed-bar" role="status">
          <div class="completed-info">
            <SettingStatus :status="{ message: `${queueState.lastCompleted.label}完成：${basename(queueState.lastCompleted.target)}` }" :title="queueState.lastCompleted.target" />
          </div>
          <div class="completed-actions">
            <button type="button" :disabled="!queueState.lastCompleted.available" @click="openCompleted(false)">打开文件</button>
            <button type="button" :disabled="!queueState.lastCompleted.available" @click="openCompleted(true)">{{ fileManagerLabel }}</button>
          </div>
        </div>
      </div>
    </section>
  </section>
</template>

<style scoped>
.tools-page { grid-template-columns: minmax(0, 1fr); gap: 16px; padding: 0 2px 10px; }
.tool-block { min-width: 0; }
.tools-page .tool-block h2 { margin: 0 8px 7px; font-size: 13px; font-weight: 600; }
.tool-block .settings-group { background: var(--panel); }
.tool-block .settings-group.locked { opacity: .62; }
.ffmpeg-notice {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  margin-bottom: 10px;
  padding: 9px 12px;
  border: 1px solid color-mix(in srgb, var(--field-error) 35%, var(--border));
  border-radius: 10px;
  background: color-mix(in srgb, var(--field-error) 7%, var(--panel));
  font-size: 12px;
}
.ffmpeg-notice span { color: var(--text); }
.ffmpeg-notice button { flex: none; }
.tool-block .query-form {
  display: grid;
  grid-template-columns: 8em minmax(0, 1fr) 6em;
  gap: 6px 12px;
}
.tool-block .file-row, .tool-block .subtitle-mux-row {
  display: grid;
  grid-template-columns: 8em minmax(0, 1fr) auto;
  gap: 6px 12px;
}
.query-form input:not([type='checkbox']) { width: 100%; }
.query-result {
  grid-column: 2 / -1;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  min-width: 0;
  padding: 0 2px 2px 6px;
}
.query-result pre {
  min-width: 0;
  padding: 0;
  font: inherit;
  color: var(--link);
}
.query-error, .query-empty {
  grid-column: 2 / -1;
  margin: 0;
  padding: 0 6px 2px;
  font-size: 12px;
}
.query-error, .field-error-text { color: var(--field-error); }
.copy-button { flex: none; min-width: 56px; }
.file-row .value { justify-content: flex-end; }
.file-actions { display: flex; align-items: center; gap: 6px; flex: none; }
.file-actions .clear-button { color: var(--muted); }
.media-row > :is(select, span) { min-width: 0; max-width: 72%; text-overflow: ellipsis; }
.format-control { display: flex; align-items: center; gap: 10px; min-width: 0; }
.format-hint { font-size: 12px; white-space: nowrap; }
.subtitle-mux-hint { font-size: 12px; text-align: right; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.subtitle-list {
  grid-column: 1 / -1;
  list-style: none;
  margin: 2px 0 0;
  padding: 0 0 0 calc(8em + 12px);
  display: grid;
  gap: 6px;
}
.subtitle-list li {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  min-width: 0;
  padding: 4px 8px;
  border-radius: 7px;
  background: color-mix(in srgb, var(--text) 4%, transparent);
}
.subtitle-list .value { min-width: 0; flex: 1; text-align: left; }
.remove-sub { flex: none; min-height: 22px; padding: 1px 8px; font-size: 11px; color: var(--muted); }
.file-drop-target-active {
  background: color-mix(in srgb, var(--accent) 10%, transparent);
  box-shadow: inset 0 0 0 1.5px color-mix(in srgb, var(--accent) 65%, transparent);
  border-radius: 8px;
}
.media-footer { display: flex; align-items: center; justify-content: space-between; gap: 8px; margin: 12px 2px 0; }
.media-footer span, .track-note { font-size: 12px; }
.media-footer .mp4-warn { color: var(--field-error); }
.track-note { margin: 0; padding: 0 12px 9px; overflow-wrap: anywhere; }
.tool-queue-card {
  margin-top: 10px;
  padding: 10px 12px;
  border-radius: 10px;
  background: var(--panel);
  box-shadow: inset 0 0 0 1px var(--divider);
  display: grid;
  gap: 6px;
}
.tool-queue-top {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  flex-wrap: wrap;
}
.tool-queue-title {
  display: flex;
  align-items: center;
  gap: 7px;
  min-width: 0;
  flex: 1;
}
.tool-queue-title strong { font-size: 12.5px; font-weight: 600; flex: none; }
.queue-badge {
  flex: none;
  font-size: 11px;
  font-weight: 600;
  font-variant-numeric: tabular-nums;
  padding: 1px 7px;
  border-radius: 999px;
  color: var(--accent);
  background: color-mix(in srgb, var(--accent) 14%, transparent);
}
.queue-filename {
  font-size: 12px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  min-width: 0;
}
.tool-queue-actions { display: flex; align-items: center; gap: 6px; flex: none; }
.queue-percent { font-size: 12px; font-variant-numeric: tabular-nums; }
.tool-queue-card .progress { margin: 2px 0 0; }
.tool-queue-card .progress:not(.indeterminate) span { background: var(--accent); }
@media (prefers-reduced-motion: no-preference) {
  .tool-queue-card .progress:not(.indeterminate) span { transition: width 160ms linear; }
}
.tool-errors { display: flex; align-items: start; gap: 8px; }
.tool-errors :deep(.field-status) { min-width: 0; flex: 1; max-height: 140px; overflow: auto; align-items: start; white-space: pre-wrap; }
.tool-errors button { flex: none; margin-top: 4px; }
.media-result-area { margin-top: 8px; display: grid; gap: 6px; }
.completed-bar {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  flex-wrap: wrap;
  padding: 6px 10px;
  border-radius: 10px;
  background: var(--panel);
  box-shadow: inset 0 0 0 1px var(--divider);
}
.completed-info { min-width: 0; flex: 1; }
.completed-info :deep(.setting-row.field-status) { min-height: 26px; padding: 0; border-top: 0; }
.completed-actions { display: flex; align-items: center; gap: 6px; flex: none; }

[data-platform='darwin'] .tool-block .settings-group { box-shadow: inset 0 0 0 1px var(--divider); }
[data-platform='darwin'] .tool-block .settings-group > .setting-row { min-height: 44px; padding: 8px 12px; }
[data-platform='darwin'] .tool-block :is(.query-form, .file-row, .subtitle-mux-row, .media-footer, .tool-queue-actions, .completed-actions, .ffmpeg-notice) button,
[data-platform='darwin'] .query-form input, [data-platform='darwin'] .media-row select { min-height: 27px; }
[data-platform='darwin'] .media-row select { min-width: 144px; }
[data-platform='darwin'] :is(.query-form, .file-row, .subtitle-mux-row, .tool-queue-actions, .completed-actions, .ffmpeg-notice) button,
[data-platform='darwin'] .media-row select {
  background-color: var(--select-fill);
  border-color: var(--select-border);
  box-shadow: 0 1px 2px var(--task-shadow);
}
[data-platform='darwin'] :is(.query-form, .file-row, .subtitle-mux-row, .tool-queue-actions, .completed-actions, .ffmpeg-notice) button:enabled:hover,
[data-platform='darwin'] .media-row select:enabled:hover { background-color: var(--select-hover); }
[data-platform='darwin'] .tool-block :deep(input:focus-visible) {
  outline-color: color-mix(in srgb, var(--accent) 65%, transparent);
  outline-offset: 0;
}
[data-platform='windows'] .tools-page .tool-block h2 { margin-left: 0; font-size: var(--win-body-size); }
[data-platform='windows'] .ffmpeg-notice,
[data-platform='windows'] .tool-queue-card,
[data-platform='windows'] .completed-bar {
  border-radius: 6px;
  box-shadow: none;
  border: 1px solid var(--win-card-border);
}
[data-platform='windows'] .subtitle-list { padding-left: 0; }
@media (max-height: 480px) {
  .tools-page { gap: 9px; }
  .media-footer { margin-top: 8px; }
}
</style>
