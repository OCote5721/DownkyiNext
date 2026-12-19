<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import type { SubtitleTrack } from '../../bindings/downkyinext.local/app/models'
import { DesktopService } from '../../bindings/downkyinext.local/app'
import { messageOf } from '../format'
import AuxiliaryHeader from './AuxiliaryHeader.vue'
import PathLabel from './PathLabel.vue'
import SelectMenu from './SelectMenu.vue'
import SettingNumber from './SettingNumber.vue'
import SettingStatus from './SettingStatus.vue'

const actionOptions = [
  { value: 'audio', label: '提取音频' },
  { value: 'video', label: '提取视频' },
  { value: 'mux', label: '混流' },
  { value: 'srt', label: '提取字幕（SRT）' },
  { value: 'ass', label: '提取字幕（ASS）' },
  { value: 'delogo', label: '淡化水印' },
] as const

const props = defineProps<{ ffmpegPath: string }>()
const emit = defineEmits<{ back: [] }>()
const id = ref('')
const hash = ref('')
const idResult = ref('')
const hashResult = ref('')
const first = ref('')
const second = ref('')
const action = ref('audio')
const track = ref(0)
const tracks = ref<SubtitleTrack[]>([])
const trackOptions = computed(() => tracks.value.map(item => ({
  value: item.number,
  label: [item.number + 1, item.language, item.title, item.codec].filter(Boolean).join(' · '),
})))
const x = ref(0), y = ref(0), width = ref(100), height = ref(50)
const subtitle = computed(() => ['srt', 'ass'].includes(action.value))
const probing = ref(false)
const trackNote = ref('')
const status = ref('')
const mediaResult = ref<HTMLElement>()
type Tool = 'convert' | 'lookup' | 'media'
const errors = ref<Record<Tool, string>>({ convert: '', lookup: '', media: '' })
const pending = ref<Tool>()
const busy = computed(() => !!pending.value)
const canProcess = computed(() => !!first.value && !busy.value && !probing.value && (action.value !== 'mux' || !!second.value))

watch([status, () => errors.value.media], () => {
  mediaResult.value?.scrollIntoView({ block: 'nearest' })
}, { flush: 'post' })

watch(id, () => { idResult.value = ''; errors.value.convert = '' })
watch(hash, () => { hashResult.value = ''; errors.value.lookup = '' })
watch([action, first, second, track, x, y, width, height], () => {
  status.value = ''
  errors.value.media = ''
})
watch([action, first], async (_, __, onCleanup) => {
  tracks.value = []
  track.value = 0
  trackNote.value = ''
  probing.value = !!first.value && subtitle.value
  if (!probing.value) return
  let current = true
  onCleanup(() => { current = false })
  try {
    const result = await DesktopService.SubtitleTracks(first.value, props.ffmpegPath)
    if (!current) return
    tracks.value = result ?? []
    if (!tracks.value.length) trackNote.value = '未检测到字幕轨'
  } catch (err) {
    if (current) trackNote.value = messageOf(err)
  } finally {
    if (current) probing.value = false
  }
})

async function run(tool: Tool, operation: () => Promise<void>) {
  if (busy.value) return
  errors.value[tool] = ''
  if (tool === 'media') status.value = ''
  pending.value = tool
  try { await operation() } catch (err) { errors.value[tool] = messageOf(err) }
  finally { pending.value = undefined }
}

function convert() {
  if (!id.value.trim()) return
  void run('convert', async () => { idResult.value = await DesktopService.ConvertID(id.value.trim()) })
}
function senders() { void run('lookup', async () => { hashResult.value = (await DesktopService.FindSenders(hash.value) ?? []).join('、') || '无匹配候选' }) }
function choose(secondFile = false) {
  void run('media', async () => {
    const path = await DesktopService.ChooseMedia()
    if (path) (secondFile ? second : first).value = path
  })
}
function process() {
  if (!canProcess.value) return
  void run('media', async () => {
    const target = await DesktopService.ChooseToolTarget(action.value, first.value)
    if (!target) return
    await DesktopService.ProcessMedia({ action: action.value, first: first.value, second: second.value, target,
      ffmpegPath: props.ffmpegPath, track: track.value, x: x.value, y: y.value, width: width.value, height: height.value })
    status.value = `已保存到 ${target}`
  })
}
</script>

<template>
  <section class="auxiliary-page tools-page" tabindex="-1" aria-label="工具箱">
    <AuxiliaryHeader title="工具箱" @back="emit('back')" />
    <section class="tool-block" aria-labelledby="query-title">
      <h2 id="query-title">编号与查询</h2>
      <div class="settings-group">
        <form class="setting-row query-form" @submit.prevent="convert">
          <label for="convert-id">AV/BV 互转</label>
          <input id="convert-id" v-model="id" :disabled="busy" spellcheck="false" placeholder="输入 AV、BV 或视频链接" />
          <button :disabled="!id.trim() || busy">{{ pending === 'convert' ? '转换中…' : '转换' }}</button>
          <pre v-if="errors.convert || idResult" :class="{ error: errors.convert }" role="status">{{ errors.convert || idResult }}</pre>
        </form>
        <form class="setting-row query-form" @submit.prevent="senders">
          <label for="sender-hash">弹幕 UID 候选</label>
          <input id="sender-hash" v-model="hash" :disabled="busy" spellcheck="false" placeholder="十六进制哈希" />
          <button :disabled="!hash.trim() || busy">{{ pending === 'lookup' ? '查询中…' : '查询' }}</button>
          <pre v-if="errors.lookup || hashResult" :class="{ error: errors.lookup }" role="status">{{ errors.lookup || hashResult }}</pre>
        </form>
      </div>
    </section>
    <section class="tool-block" aria-labelledby="media-title">
      <h2 id="media-title">本地媒体处理</h2>
      <div class="settings-group">
        <div class="setting-row media-row">
          <span>操作</span>
          <SelectMenu v-model="action" :options="actionOptions" :disabled="busy" aria-label="操作" />
        </div>
        <div class="setting-row file-row">
          <span>{{ action === 'mux' ? '视频文件' : '媒体文件' }}</span>
          <PathLabel class="value" :class="{ muted: !first }" :path="first || '尚未选择'" />
          <button type="button" :disabled="busy" aria-label="选择媒体文件" @click="choose()">选择…</button>
        </div>
        <div v-if="action === 'mux'" class="setting-row file-row">
          <span>音频文件</span>
          <PathLabel class="value" :class="{ muted: !second }" :path="second || '尚未选择'" />
          <button type="button" :disabled="busy" aria-label="选择音频文件" @click="choose(true)">选择…</button>
        </div>
        <template v-if="subtitle">
          <div v-if="!first || probing || tracks.length" class="setting-row media-row">
            <span>字幕轨</span>
            <span v-if="!first || probing" class="muted" role="status">{{ probing ? '正在读取字幕轨…' : '请先选择媒体文件' }}</span>
            <SelectMenu v-else v-model="track" :options="trackOptions" :disabled="busy" aria-label="字幕轨" />
          </div>
          <template v-else>
            <SettingNumber v-model="track" label="字幕轨编号（从 0 开始）" :min="0" :disabled="busy" />
            <p class="track-note muted" role="status">{{ trackNote }}，可手动填写轨道编号。</p>
          </template>
        </template>
        <div v-if="action === 'delogo'" class="setting-row region">
          <div><SettingNumber v-model="x" label="起点 X" :min="0" :disabled="busy" /></div>
          <div><SettingNumber v-model="y" label="起点 Y" :min="0" :disabled="busy" /></div>
          <div><SettingNumber v-model="width" label="宽度" :min="1" :disabled="busy" /></div>
          <div><SettingNumber v-model="height" label="高度" :min="1" :disabled="busy" /></div>
        </div>
      </div>
      <div class="media-footer">
        <span class="muted">{{ action === 'delogo' ? '坐标和尺寸以像素为单位' : '使用 FFmpeg 处理，保留原文件' }}</span>
        <button type="button" class="primary" :disabled="!canProcess" @click="process">{{ pending === 'media' ? '处理中…' : '另存处理结果…' }}</button>
      </div>
      <div v-if="errors.media || status" ref="mediaResult">
        <SettingStatus :status="{ error: !!errors.media, message: errors.media || status }" />
      </div>
    </section>
  </section>
</template>

<style scoped>
.tools-page { grid-template-columns: minmax(0, 1fr); gap: 16px; padding: 0 2px 10px; }
.tool-block { min-width: 0; }
.tools-page .tool-block h2 { margin: 0 8px 7px; font-size: 13px; font-weight: 600; }
.tool-block .settings-group { background: var(--panel); }
.tool-block .query-form, .tool-block .file-row {
  display: grid;
  grid-template-columns: 8em minmax(0, 1fr) 6em;
  gap: 6px 12px;
}
.query-form input:not([type='checkbox']) { width: 100%; }
.query-form pre { grid-column: 2 / -1; padding: 0 6px 3px; font: inherit; color: var(--link); }
.query-form pre.error { color: var(--field-error); }
.file-row .value { justify-content: flex-end; }
.media-row > :is(select, span) { min-width: 0; max-width: 72%; text-overflow: ellipsis; }
.tool-block .region { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 4px 28px; }
.region :deep(.setting-row) { padding: 0; min-height: 32px; }
.region :deep(input[type='number']) { text-align: right; }
.media-footer { display: flex; align-items: center; justify-content: space-between; gap: 8px; margin: 12px 2px 0; }
.media-footer span, .track-note { font-size: 12px; }
.track-note { margin: 0; padding: 0 12px 9px; overflow-wrap: anywhere; }
[data-platform='darwin'] .tool-block .settings-group { box-shadow: inset 0 0 0 1px var(--divider); }
[data-platform='darwin'] .tool-block .settings-group > .setting-row { min-height: 44px; padding: 8px 12px; }
[data-platform='darwin'] .tool-block :is(.query-form, .file-row, .media-footer) button,
[data-platform='darwin'] .query-form input, [data-platform='darwin'] .media-row select { min-height: 27px; }
[data-platform='darwin'] .media-row select { min-width: 144px; }
[data-platform='darwin'] :is(.query-form, .file-row) button,
[data-platform='darwin'] .media-row select {
  background-color: var(--select-fill);
  border-color: var(--select-border);
  box-shadow: 0 1px 2px var(--task-shadow);
}
[data-platform='darwin'] :is(.query-form, .file-row) button:enabled:hover,
[data-platform='darwin'] .media-row select:enabled:hover { background-color: var(--select-hover); }
[data-platform='darwin'] .tool-block :deep(input:focus-visible) {
  outline-color: color-mix(in srgb, var(--accent) 65%, transparent);
  outline-offset: 0;
}
[data-platform='windows'] .tools-page .tool-block h2 { margin-left: 0; font-size: var(--win-body-size); }
@media (max-height: 480px) {
  .tools-page { gap: 9px; }
  .media-footer { margin-top: 8px; }
}
</style>
