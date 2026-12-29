<script setup lang="ts">
import PathLabel from './components/PathLabel.vue'
import { computed, onMounted, onUnmounted, ref, watch } from 'vue'
import { Browser } from '@wailsio/runtime'
import { DesktopService, PreviewService } from '../bindings/downkyinext.local/app'
import type { Choice, PlaybackOptions, Video } from '../bindings/downkyinext.local/app/download/models'
import type { Settings } from '../bindings/downkyinext.local/app/queue/models'
import { audioQualities, codecs, duration, messageOf, qualities } from './format'
import PlaybackSelectors from './components/PlaybackSelectors.vue'
import EmptyState from './components/EmptyState.vue'
import SelectMenu from './components/SelectMenu.vue'
import WarningDialog from './components/WarningDialog.vue'

const qualityOptions = qualities.map(([value, label]) => ({ value, label }))
const codecOptions = codecs.map(([value, label]) => ({ value, label }))
const audioQualityOptions = audioQualities.map(([value, label]) => ({ value, label }))

const props = defineProps<{ settings: Settings, incomingLink: string, hasJobs: boolean, transfers: number, platform: string, active: boolean }>()
const emit = defineEmits<{ 'show-queue': [], consumed: [], modal: [open: boolean] }>()
const linkInput = ref<HTMLInputElement>()
const link = ref('')
const source = ref('')
const video = ref<Video>()
const selected = ref<number[]>([])
const filter = ref('')
const directory = ref('')
const error = ref('')
const parsing = ref(false)
const loadingChoices = ref(false)
const queuing = ref(false)
const enqueueFeedback = ref('')
let feedbackTimer: ReturnType<typeof setTimeout> | undefined
function resetFeedback() {
  clearTimeout(feedbackTimer)
  enqueueFeedback.value = ''
}
function showSuccess(message = '✓ 已加入队列') {
  resetFeedback()
  enqueueFeedback.value = message
  feedbackTimer = setTimeout(resetFeedback, 1500)
}
const confirmation = ref<{ duplicates: number[], missing: boolean, added: number, automatic: boolean }>()
const showConfirmation = computed(() => props.active && !!confirmation.value)
watch(showConfirmation, open => emit('modal', open), { flush: 'sync' })
const confirmationText = computed(() => {
  const check = confirmation.value
  if (!check) return ''
  return [
    check.added ? `已加入 ${check.added} 个新分集。` : '',
    check.duplicates.length ? `${check.duplicates.length} 个分集已有任务或成品。重新下载会创建新任务，保留原文件。` : '',
    check.missing ? '缺少 FFmpeg，可先下载源文件，配置后在队列重试混流。' : '',
  ].join('')
})
const playback = ref<Record<number, { options: PlaybackOptions, choice: Choice }>>({})
const playbackErrors = ref<Record<number, string>>({})
const preferred = ref({ quality: 120, codec: 7, audio: 30280 })
let pending: ReturnType<typeof PreviewService.Parse> | undefined
let pendingPlayback: ReturnType<typeof PreviewService.Playback> | undefined
let playbackVersion = 0
let clipboardTimer: ReturnType<typeof setInterval> | undefined
let lastClipboard = ''
let checkingClipboard = false

onMounted(() => {
  linkInput.value?.focus()
  clipboardTimer = setInterval(async () => {
    const mode = props.settings.clipboard
    if (!props.active || document.hidden || mode === 'off' || confirmation.value || checkingClipboard || parsing.value || loadingChoices.value || queuing.value) return
    checkingClipboard = true
    try {
      const text = await DesktopService.ClipboardSource()
      if (text && text !== lastClipboard && props.settings.clipboard === mode) {
        link.value = text
        if (mode === 'parse') void submit()
      }
      lastClipboard = text
    } catch {
      // A temporary clipboard error should not interrupt manual parsing.
    } finally { checkingClipboard = false }
  }, 1200)
})
onUnmounted(() => { resetFeedback(); clearInterval(clipboardTimer); pending?.cancel(); clearPlayback() })

const visibleParts = computed(() => {
  const term = filter.value.trim().toLowerCase()
  const item = video.value
  return item?.pages?.filter(part => `P${part.page} ${part.part || item.title}`.toLowerCase().includes(term)) ?? []
})
const metadata = computed(() => {
  const item = video.value
  if (!item) return ''
  const date = item.pubdate && new Date(item.pubdate * 1000)
  return [item.tname, date && Number.isFinite(date.getTime()) ? date.toLocaleString() : ''].filter(Boolean).join(' · ')
})
const stats = computed(() => {
  const values = video.value?.stat
  if (!values) return []
  const counters: Array<[number | null | undefined, string]> = [
    [values.view, '播放'], [values.danmaku, '弹幕'], [values.reply, '评论'], [values.like, '点赞'],
    [values.coin, '投币'], [values.favorite, '收藏'], [values.share, '分享'],
  ]
  return counters.filter(([count]) => typeof count === 'number')
})
const target = computed(() => directory.value || props.settings.directory)
watch(() => props.settings.directory, () => { directory.value = '' })
watch([target, () => selected.value.join(','), () => props.settings.content, () => props.settings.ffmpegPath], () => {
  resetFeedback()
  confirmation.value = undefined
})
const includesAudio = computed(() => ['both', 'audio'].includes(props.settings.content))
const validLink = computed(() => /\b(?:BV[0-9a-z]{10}|(?:av|ss|ep|md)\d+)\b|bilibili\.com\/|b23\.tv\//i.test(link.value) || link.value.trim() === 'demo')

watch(() => [props.settings.quality, props.settings.codec, props.settings.audio], ([quality, codec, audio]) => {
  preferred.value = { quality, codec, audio }
}, { immediate: true })
watch(() => props.incomingLink, value => {
  if (value) { clear(); link.value = value; emit('consumed'); void submit() }
})

async function submit() {
  if (!validLink.value || parsing.value || loadingChoices.value || queuing.value) return
  pending?.cancel()
  resetFeedback()
  const submitted = link.value.trim()
  error.value = ''
  parsing.value = true
  confirmation.value = undefined
  clearPlayback()
  const request = PreviewService.Parse(submitted)
  pending = request
  try {
    const result = await request
    if (pending !== request) return
    source.value = submitted
    video.value = result
    selected.value = [result.selectedPage]
    filter.value = ''
    parsing.value = false
    if (props.settings.autoParse) {
      const completed = await loadChoices(props.settings.parseScope === 'all')
      if (!completed) return
    }
    if (pending === request && props.settings.autoDownload && submitted !== 'demo') await enqueue('auto')
  } catch (err) {
    if (pending === request) error.value = messageOf(err)
  } finally {
    if (pending === request) { pending = undefined; parsing.value = false }
  }
}

function clear() {
  const request = pending
  pending = undefined
  request?.cancel()
  parsing.value = false
  link.value = ''
  source.value = ''
  video.value = undefined
  filter.value = ''
  selected.value = []
  clearPlayback()
  error.value = ''
  confirmation.value = undefined
  linkInput.value?.focus()
}

function clearPlayback() {
  playbackVersion++
  pendingPlayback?.cancel()
  pendingPlayback = undefined
  loadingChoices.value = false
  playback.value = {}
  playbackErrors.value = {}
}

function toggleAll() {
  const pages = visibleParts.value.map(part => part.page)
  const everythingSelected = pages.every(page => selected.value.includes(page))
  selected.value = everythingSelected
    ? selected.value.filter(page => !pages.includes(page))
    : [...new Set([...selected.value, ...pages])]
}

async function chooseDirectory() {
  try {
    const result = await DesktopService.ChooseDirectory(target.value)
    if (result) directory.value = result
  } catch (err) { error.value = messageOf(err) }
}

async function loadChoices(all = false) {
  const current = video.value
  if (!current || loadingChoices.value) return
  const version = ++playbackVersion
  const chosen = { ...preferred.value, exact: false }
  loadingChoices.value = true
  error.value = ''
  const pages = all ? current.pages?.map(part => part.page) ?? [] : [...selected.value]
  let restricted = false
  for (const page of pages) {
    delete playbackErrors.value[page]
    const request = PreviewService.Playback(source.value, page, chosen, current.pages?.find(part => part.page === page)?.cid ?? 0)
    pendingPlayback = request
    try {
      const options = await request
      if (version !== playbackVersion) return
      const previous = playback.value[page]?.choice
      const choice = previous && options.choices?.find(option => option.quality === previous.quality
        && option.codec === previous.codec && option.audio === previous.audio)
      playback.value[page] = { options, choice: choice ?? options.recommended }
    } catch (err) {
      if (version !== playbackVersion) return
      delete playback.value[page]
      playbackErrors.value[page] = messageOf(err)
      // Wails exposes the backend error fields on Error.cause.
      if (err instanceof Error && typeof err.cause === 'object' && err.cause !== null &&
          'failure' in err.cause && err.cause.failure === 'risk-control') {
        restricted = true
        break
      }
    }
  }
  pendingPlayback = undefined
  loadingChoices.value = false
  return !restricted
}

async function openUploader(uid: number) {
  if (!Number.isSafeInteger(uid) || uid <= 0) return
  try { await Browser.OpenURL(`https://space.bilibili.com/${uid}`) }
  catch (err) { error.value = messageOf(err) }
}

function cancelConfirmation() {
  // Fresh episodes may already have been saved before asking about duplicates.
  if (confirmation.value?.added) showSuccess(`✓ 已加入 ${confirmation.value.added} 项`)
  confirmation.value = undefined
}

async function enqueue(mode: 'manual' | 'all' | 'new' | 'auto' = 'manual') {
  const current = video.value
  if (!current || !selected.value.length || queuing.value || enqueueFeedback.value) return
  if (source.value === 'demo') { error.value = '请输入真实的 B 站链接再下载。'; return }
  const input = source.value
  let output = target.value
  const pages = [...selected.value]
  const stillCurrent = () => video.value === current && target.value === output && pages.join(',') === selected.value.join(',')
  queuing.value = true
  error.value = ''
  try {
    if ((mode === 'manual' || mode === 'auto') && !props.settings.directFolder) {
      if (mode === 'auto') return
      output = await DesktopService.ConfirmDownloadDirectory(output)
      if (!output) return
      directory.value = output
    }
    if (!pages.length || video.value !== current) return
    const choices: Record<number, Choice> = {}
    for (const page of pages) {
      choices[page] = playback.value[page]?.choice ?? { ...preferred.value, exact: false }
    }
    const cids = Object.fromEntries((current.pages ?? []).map(part => [part.page, part.cid]))
    const add = (batch: number[], automatic: boolean) =>
      DesktopService.Enqueue(input, output, batch, choices, automatic, cids)
    let added: number
    if (mode === 'manual' || mode === 'auto') {
      const automatic = mode === 'auto'
      const check = await DesktopService.CheckDownload(current, output, pages, automatic)
      if (!stillCurrent()) return
      const duplicates = check.duplicates ?? []
      const missing = check.missingFFmpeg
      if (duplicates.length || missing) {
        const fresh = pages.filter(page => !duplicates.includes(page))
        added = !missing && fresh.length ? await add(fresh, false) : 0
        if (stillCurrent()) confirmation.value = { duplicates, missing, added, automatic }
        return
      }
      added = await add(pages, automatic)
    } else {
      const check = confirmation.value
      if (!check) return
      const batch = mode === 'new' ? pages.filter(page => !check.duplicates.includes(page))
        : check.added ? check.duplicates : pages
      if (!batch.length) return
      added = await add(batch, check.automatic)
    }
    confirmation.value = undefined
    if (added > 0 && stillCurrent()) showSuccess()
  } catch (err) {
    confirmation.value = undefined
    error.value = messageOf(err)
  } finally { queuing.value = false }
}

</script>

<template>
  <section class="download-page" aria-label="下载">
    <form class="input-row" @submit.prevent="submit">
      <input id="video-link" ref="linkInput" v-model="link" type="text" autocomplete="off" aria-label="视频链接"
        placeholder="B 站链接、BV 号或 av 号" :disabled="parsing || loadingChoices" />
      <button type="submit" class="primary" :disabled="!validLink || parsing || loadingChoices || queuing">解析</button>
      <button type="button" :disabled="(!link && !video) || queuing" @click="clear">清空</button>
    </form>
    <p v-if="error && video && !parsing" class="error" role="alert">{{ error }}</p>
    <div v-if="parsing" class="empty" role="status"><span class="loading-icon" aria-hidden="true" />正在解析链接…</div>
    <div v-else-if="video" class="video-preview" tabindex="-1">
      <div class="video-info">
        <img v-if="video.pic" :src="video.pic" alt="" class="cover" referrerpolicy="no-referrer" />
        <div class="video-heading">
          <h1 :title="video.title">{{ video.title }}</h1>
          <p v-if="metadata" class="muted">{{ metadata }}</p>
        </div>
        <div v-if="video.owner?.name" class="video-owner">
          <img v-if="video.owner.face" :src="video.owner.face" alt="" referrerpolicy="no-referrer" />
          <button v-if="video.owner.mid > 0" class="text-link" :title="video.owner.name" @click="openUploader(video.owner.mid)">{{ video.owner.name }}</button>
          <span v-else :title="video.owner.name">{{ video.owner.name }}</span>
        </div>
      </div>
      <div v-if="stats.length" class="video-stats muted">
        <span v-for="[count, label] in stats" :key="label">{{ count?.toLocaleString() }} {{ label }}</span>
      </div>
      <details v-if="video.desc?.trim()" :key="source"><summary>简介</summary><p>{{ video.desc }}</p></details>
      <div class="episode-toolbar">
        <input v-if="(video.pages?.length ?? 0) > 1" v-model="filter" aria-label="搜索分集名称" placeholder="搜索分集名称" />
        <span class="spacer" />
        <button :disabled="!selected.length || loadingChoices" @click="loadChoices()">{{ loadingChoices ? '解析中…' : '解析所选分集' }}</button>
        <button :disabled="!visibleParts.length || loadingChoices" @click="toggleAll">{{ visibleParts.length && visibleParts.every(part => selected.includes(part.page)) ? '取消全选' : '全选' }}</button>
      </div>
      <div class="episode-list" tabindex="-1" :aria-busy="loadingChoices">
        <p v-if="!visibleParts.length" class="muted">没有匹配的分集</p>
        <div v-for="part in visibleParts" :key="part.page" class="episode-row" :class="{ selected: selected.includes(part.page) }">
          <div class="episode-heading">
            <label><input v-model="selected" type="checkbox" :value="part.page" :disabled="loadingChoices" /><span :title="part.part || video.title">P{{ part.page }}&ensp;{{ part.part || video.title }}</span></label>
            <span v-if="part.duration > 0" class="muted time">{{ duration(part.duration) }}</span>
          </div>
          <PlaybackSelectors v-if="playback[part.page]" v-model="playback[part.page].choice"
            :page="part.page" :options="playback[part.page].options" :disabled="loadingChoices" />
          <p v-else-if="playbackErrors[part.page]" class="playback-error muted" role="status">{{ playbackErrors[part.page] }}</p>
        </div>
      </div>
    </div>
    <div v-else-if="error" class="empty" role="alert"><span class="lookup-error-icon" aria-hidden="true">!</span><span>{{ error }}</span></div>
    <EmptyState v-else page="download" />
    <WarningDialog v-if="confirmation && showConfirmation" :platform="platform" informational :busy="queuing"
      :title="confirmation.duplicates.length ? '重新下载已有分集？' : '未找到 FFmpeg'"
      :target="video?.title" :message="confirmationText"
      :alternative="confirmation.missing && confirmation.duplicates.length && confirmation.duplicates.length < selected.length ? '仅下载新分集' : undefined"
      :confirm-label="!confirmation.duplicates.length ? '先下载源文件' : confirmation.missing ? '全部下载' : '重新下载'"
      @cancel="cancelConfirmation" @alternative="enqueue('new')" @confirm="enqueue('all')" />
    <footer class="download-options">
      <div class="path-row"><button @click="chooseDirectory">下载目录…</button><PathLabel :path="target" /></div>
      <div class="preference-row">
        <span class="select-field pref-quality"><span>默认画质</span><SelectMenu v-model="preferred.quality" :options="qualityOptions" aria-label="默认画质" /></span>
        <span class="select-field pref-codec"><span>优先编码</span><SelectMenu v-model="preferred.codec" :options="codecOptions" aria-label="优先编码" /></span>
        <span class="select-field pref-audio"><span>默认音质</span><SelectMenu v-model="preferred.audio" :options="audioQualityOptions" aria-label="默认音质" :disabled="!includesAudio" /></span>
      </div>
      <div class="actions-end">
        <span v-if="transfers" class="transfer-count muted" role="status">{{ transfers }} 项下载中</span>
        <button v-if="hasJobs" @click="emit('show-queue')">查看下载队列</button>
        <button class="primary" aria-live="polite" :disabled="!selected.length || queuing || parsing || loadingChoices || !!confirmation"
          :aria-disabled="!!enqueueFeedback || undefined" @click="enqueue()">
          {{ queuing ? '正在入队…' : enqueueFeedback || `下载所选（${selected.length}）` }}
        </button>
      </div>
    </footer>
  </section>
</template>
