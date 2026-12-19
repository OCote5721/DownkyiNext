<script setup lang="ts">
import PathLabel from './PathLabel.vue'
import { computed, inject, ref, watch, type Ref } from 'vue'
import type { SubtitleTrack } from '../../bindings/downkyinext.local/app/models'
import { DesktopService } from '../../bindings/downkyinext.local/app'
import { messageOf } from '../format'
import SelectMenu from './SelectMenu.vue'

const platform = inject<Ref<string>>('platform')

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
let subtitleQuery = 0
watch([action, first], async ([type, input]) => {
  const query = ++subtitleQuery
  tracks.value = []
  track.value = 0
  if (!input || !['srt', 'ass'].includes(type)) return
  try {
    const result = await DesktopService.SubtitleTracks(input, props.ffmpegPath)
    if (query === subtitleQuery) tracks.value = result ?? []
  } catch (err) { if (query === subtitleQuery) error.value = messageOf(err) }
})
const x = ref(0), y = ref(0), width = ref(100), height = ref(50)
const status = ref('')
const error = ref('')
const busy = ref(false)

async function run(operation: () => Promise<void>) {
  error.value = ''; status.value = ''; busy.value = true
  try { await operation() } catch (err) { error.value = messageOf(err) }
  finally { busy.value = false }
}

function convert() { void run(async () => { idResult.value = await DesktopService.ConvertID(id.value) }) }
function senders() { void run(async () => { hashResult.value = (await DesktopService.FindSenders(hash.value) ?? []).join('、') || '无匹配候选' }) }
function choose(secondFile = false) {
  void run(async () => {
    const path = await DesktopService.ChooseMedia()
    if (path) (secondFile ? second : first).value = path
  })
}
function process() {
  void run(async () => {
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
    <div class="auxiliary-header">
      <button type="button" class="back-button" @click="emit('back')">
        <svg v-if="platform === 'windows'" width="14" height="14" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
          <path d="M11 4.5 5.5 10 11 15.5M6 10h9.5" />
        </svg>
        <span v-else aria-hidden="true">‹ </span>返回
      </button>
      <h1>工具箱</h1>
    </div>
    <p v-if="error" class="error" role="alert">{{ error }}</p>
    <p v-if="status" class="muted" role="status">{{ status }}</p>
    <div class="settings-group">
      <form class="setting-row" @submit.prevent="convert"><label for="convert-id">AV/BV 互转</label><input id="convert-id" v-model="id" :disabled="busy" placeholder="输入 AV、BV 或视频链接" /><button :disabled="!id || busy">转换</button></form>
      <pre v-if="idResult">{{ idResult }}</pre>
      <form class="setting-row" @submit.prevent="senders"><label for="sender-hash">弹幕 UID 候选</label><input id="sender-hash" v-model="hash" :disabled="busy" placeholder="十六进制哈希" /><button :disabled="!hash || busy">查询</button></form>
      <pre v-if="hashResult">{{ hashResult }}</pre>
    </div>
    <h2>本地媒体处理</h2>
    <div class="settings-group">
      <div class="setting-row"><span>操作</span><SelectMenu v-model="action" :options="actionOptions" :disabled="busy" aria-label="操作" /></div>
      <div class="setting-row"><button type="button" :disabled="busy" @click="choose()">选择媒体文件…</button><PathLabel class="muted value" :path="first || '尚未选择'" /></div>
      <div v-if="action === 'mux'" class="setting-row"><button type="button" :disabled="busy" @click="choose(true)">选择音频文件…</button><PathLabel class="muted value" :path="second || '尚未选择'" /></div>
      <div v-if="['srt', 'ass'].includes(action)" class="setting-row"><span>字幕轨</span>
        <SelectMenu v-if="tracks.length" v-model="track" :options="trackOptions" :disabled="busy" aria-label="字幕轨" />
        <input v-else v-model.number="track" type="number" min="0" :disabled="busy" aria-label="字幕轨编号，从 0 开始" /></div>
      <div v-if="action === 'delogo'" class="setting-row geometry"><label>X <input v-model.number="x" type="number" min="0" :disabled="busy" /></label><label>Y <input v-model.number="y" type="number" min="0" :disabled="busy" /></label><label>宽 <input v-model.number="width" type="number" min="1" :disabled="busy" /></label><label>高 <input v-model.number="height" type="number" min="1" :disabled="busy" /></label></div>
      <div class="setting-row button-row"><button type="button" class="primary" :disabled="!first || busy || action === 'mux' && !second" @click="process">{{ busy ? '处理中…' : '另存处理结果…' }}</button></div>
    </div>
  </section>
</template>
