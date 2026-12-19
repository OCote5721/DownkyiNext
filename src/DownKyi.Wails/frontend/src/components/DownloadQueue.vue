<script setup lang="ts">
import { computed, nextTick, onMounted, onUnmounted, ref, shallowRef, watch } from 'vue'
import { Events } from '@wailsio/runtime'
import { DesktopService } from '../../bindings/downkyinext.local/app'
import type { QueueFiles, QueueMenuItem } from '../../bindings/downkyinext.local/app/models'
import type { Job } from '../../bindings/downkyinext.local/app/queue/models'
import { audioLabel, codecLabel, messageOf, qualityLabel, size } from '../format'
import ActionMenu from './ActionMenu.vue'
import EmptyState from './EmptyState.vue'
import QueueAction from './QueueAction.vue'
import WarningDialog from './WarningDialog.vue'

type Confirmation = {
  title: string, message: string, target?: string, confirmLabel: string, cancelLabel?: string,
  action: () => Promise<unknown>
}
const emit = defineEmits<{ modal: [open: boolean] }>()

const props = defineProps<{ jobs: Job[], active: boolean, platform: string }>()
const expanded = ref(new Set<string>())
const list = ref<HTMLElement>()

// Measure only on removal, never on transfer progress updates.
watch(() => props.jobs.length, async (count, previous) => {
  if (count >= previous) return
  const ids = new Set(props.jobs.map(job => job.id))
  for (const id of expanded.value) if (!ids.has(id)) expanded.value.delete(id)
  const root = list.value
  if (!root || !props.active || !count || matchMedia('(prefers-reduced-motion: reduce)').matches) return
  const bounds = root.getBoundingClientRect()
  const positions = new Map<Element, number>()
  for (const card of Array.from(root.children)) {
    const rect = card.getBoundingClientRect()
    if (rect.top >= bounds.bottom) break
    if (rect.bottom > bounds.top) positions.set(card, rect.top)
  }
  await nextTick()
  if (root !== list.value || !props.active) return
  for (const [card, top] of positions) {
    if (!card.isConnected) continue
    const distance = top - card.getBoundingClientRect().top
    if (distance > 0) card.animate([{ transform: `translateY(${Math.min(distance, 32)}px)` }, { transform: 'none' }],
      { duration: 160, easing: 'ease-out' })
  }
})
function toggle(id: string) {
  if (expanded.value.has(id)) expanded.value.delete(id)
  else expanded.value.add(id)
}

type Command = QueueMenuItem & { destructive?: boolean, run: () => void }
let menuSession = 0
const menu = shallowRef<{ session: number, id: string, anchor: HTMLButtonElement, anchorTop: number, web: boolean }>()
const error = ref('')
const confirmation = shallowRef<Confirmation>()
watch(confirmation, value => emit('modal', !!value))
const files = ref<Partial<Record<string, QueueFiles>>>({})
const completed = computed(() => props.jobs.filter(job => job.status === 'completed'))
const fileRecords = computed(() => JSON.stringify(props.jobs.filter(job => job.status === 'completed' || job.status === 'failed')
  .map(job => [job.id, job.status, job.result.path, job.work])))
const transfers = computed(() => props.jobs.filter(transferring).length)
const cancelable = computed(() => props.jobs.filter(job => canCancel(job) || job.status === 'cancel-pending'))
const canceled = computed(() => props.jobs.filter(job => job.status === 'canceled'))
const labels: Record<string, string> = {
  waiting: '等待下载', resolving: '正在解析播放流', downloading: '正在下载', muxing: '正在混流', publishing: '正在保存',
  paused: '已暂停', failed: '失败', canceled: '已取消', completed: '已完成', stopping: '正在停止', attachments: '正在保存附件', 'cancel-pending': '取消待确认',
}

const fileRefresh = ref(0)
// App activation, native focus and WebView focus can arrive together.
let refreshTimer: ReturnType<typeof setTimeout> | undefined
function refreshFiles() {
  if (!props.active) return
  clearTimeout(refreshTimer)
  refreshTimer = setTimeout(() => { if (props.active) fileRefresh.value++ }, 80)
}
const stopFileEvents = Events.On('queue:check-files', refreshFiles)
onMounted(() => window.addEventListener('focus', refreshFiles))
onUnmounted(() => {
  stopFileEvents()
  clearTimeout(refreshTimer)
  window.removeEventListener('focus', refreshFiles)
})

watch([() => props.active, fileRecords, fileRefresh], async ([active], _, onCleanup) => {
  if (!active) return
  if (fileRecords.value === '[]') { files.value = {}; return }
  let current = true
  onCleanup(() => { current = false })
  try {
    const metadata = await DesktopService.QueueFileDetails()
    if (current) files.value = metadata ?? {}
  } catch {
    if (current) files.value = {}
  }
}, { immediate: true })

watch(() => props.active, active => {
  if (!active) {
    menu.value = undefined
    confirmation.value = undefined
  }
})

function transferring(job: Job) { return job.status === 'running' && job.stage === 'downloading' }
function canPause(job: Job) { return job.status === 'running' || job.status === 'waiting' }
function canCancel(job: Job) { return canPause(job) || job.status === 'paused' }
function basename(path: string) { return path.split(/[\\/]/).pop() || path }

const batchLabels = {
  pause: '正在暂停…', resume: '正在继续…', cancel: '正在取消…',
  completed: '正在清除已完成记录…', canceled: '正在清除已取消任务…',
}
const batch = ref<keyof typeof batchLabels>()
const batchTargets = shallowRef(new Set<string>())
const pending = ref(new Set<string>())
function busy(id: string) { return batchTargets.value.has(id) || pending.value.has(id) }
const batchBlocked = computed(() => !!batch.value || pending.value.size > 0)
async function runBatch(action: keyof typeof batchLabels, ids: string[] = []) {
  if (batchBlocked.value) return
  const targets = action === 'pause' ? props.jobs.filter(canPause).map(job => job.id)
    : action === 'resume' ? props.jobs.filter(job => job.status === 'paused').map(job => job.id) : ids
  batchTargets.value = new Set(targets)
  batch.value = action
  try {
    if (action === 'completed') await DesktopService.ClearCompleted(ids)
    else if (action === 'canceled') await DesktopService.ClearCanceled(ids)
    else await DesktopService.BatchAction(action, ids)
  } finally {
    batchTargets.value = new Set()
    batch.value = undefined
  }
}

async function act(operation: () => Promise<unknown>) {
  menu.value = undefined
  confirmation.value = undefined
  error.value = ''
  try { await operation() } catch (err) { error.value = messageOf(err) }
}

function ask(prompt: Confirmation) {
  if (confirmation.value || !props.active) return
  menu.value = undefined
  error.value = ''
  confirmation.value = prompt
}

function confirmBatch(action: 'cancel' | 'completed' | 'canceled') {
  const selection = { cancel: cancelable, completed, canceled }[action]
  const ids = selection.value.map(job => job.id)
  if (!ids.length) return
  const prompts = {
    cancel: {
      title: `取消 ${ids.length} 项下载？`, message: '取消后将清理这些任务的中转文件，无法继续原下载。',
      cancelLabel: '返回', confirmLabel: '取消下载',
    },
    completed: {
      title: `清除 ${ids.length} 条已完成记录？`, message: '已保存的文件和附件会保留，其他任务不受影响。',
      confirmLabel: '清除记录',
    },
    canceled: {
      title: `清除 ${ids.length} 条已取消记录？`, message: '将清理剩余的中转文件，保留已保存的文件。',
      confirmLabel: '清除记录',
    },
  }
  ask({ ...prompts[action], action: () => runBatch(action, ids) })
}

// A fast RPC can finish before the second click of a double-click.
// Keyboard activation reports detail 0 and remains available.
function ignoreRepeatedClick(event: MouseEvent) {
  if (event.detail > 1) event.stopPropagation()
}

async function runTask(job: Job, operation: () => Promise<unknown>) {
  if (busy(job.id)) return
  pending.value.add(job.id)
  try { await operation() }
  finally { pending.value.delete(job.id) }
}

function taskAction(job: Job, action: 'pause' | 'resume' | 'retry' | 'cancel') {
  void act(() => runTask(job, () => DesktopService.TaskAction(job.id, action)))
}

function confirmCancel(job: Job) {
  ask({
    title: '取消这项下载？', target: job.title,
    message: '取消后将清理这项任务的中转文件，无法继续原下载。',
    cancelLabel: '返回', confirmLabel: '取消下载',
    action: () => runTask(job, async () => {
      const current = props.jobs.find(item => item.id === job.id)
      if (current && canCancel(current)) await DesktopService.TaskAction(job.id, 'cancel')
    }),
  })
}

function remove(job: Job) {
  const saved = job.status === 'completed'
  ask({
    title: saved ? '移除这条下载记录？' : '移除这项任务？',
    target: job.result.path ? basename(job.result.path) : job.title,
    message: saved ? '已保存的文件和附件会保留。' : '将清理中转文件，保留已保存的文件和附件。',
    confirmLabel: saved ? '移除记录' : '移除任务',
    action: () => runTask(job, () => DesktopService.TaskAction(job.id, 'remove')),
  })
}

function reveal(job: Job) {
  void act(() => DesktopService.OpenResult(job.id, true))
}

function openAttachment(job: Job, index: number) {
  void act(() => DesktopService.OpenAttachment(job.id, index))
}

function commandsFor(job?: Job): Command[] {
  if (!job) return [
    { title: '取消全部下载…', icon: 'xmark.circle', destructive: true, disabled: !cancelable.value.length, divider: false,
      run: () => confirmBatch('cancel') },
    { title: '清除已取消任务…', icon: 'trash', disabled: !canceled.value.length, divider: true,
      run: () => confirmBatch('canceled') },
    { title: '清除已完成任务…', icon: 'checkmark.circle', disabled: !completed.value.length, divider: false,
      run: () => confirmBatch('completed') },
  ]
  return [
    { title: props.platform === 'darwin' ? '在 Finder 中显示' : '在文件管理器中显示', icon: 'folder',
      disabled: !files.value[job.id]?.available, divider: false, run: () => reveal(job) },
    ...(job.result.attachments ?? []).map((path, index) => ({
      title: basename(path), icon: 'paperclip', disabled: false, divider: index === 0,
      run: () => openAttachment(job, index),
    })),
    { title: '移除记录…', icon: 'trash', destructive: true, disabled: false, divider: true, run: () => remove(job) },
  ]
}

// Progress snapshots and file checks can change eligibility while a menu is open.
const menuCommands = computed(() => {
  const id = menu.value?.id
  if (!id) return []
  if (id === 'all') return commandsFor()
  const job = completed.value.find(item => item.id === id)
  return job ? commandsFor(job) : []
})
watch(menuCommands, commands => {
  if (!commands.length) menu.value = undefined
})

function chooseCommand(index: number) {
  const current = menu.value
  const command = menuCommands.value[index]
  menu.value = undefined
  if (!current || (current.id === 'all' ? batchBlocked.value : busy(current.id))) return
  if (!command || command.disabled) return
  current.anchor.focus({ preventScroll: true })
  command.run()
}

function onQueueScroll() {
  // Keyboard navigation may have already scrolled the trigger into view before click.
  const current = menu.value
  if (current && Math.abs(current.anchor.getBoundingClientRect().top - current.anchorTop) > 2) menu.value = undefined
}

async function toggleMenu(event: MouseEvent, job?: Job) {
  const id = job?.id ?? 'all'
  if (menu.value?.id === id) {
    menu.value = undefined
    return
  }
  const anchor = event.currentTarget as HTMLButtonElement
  const { right, top, bottom } = anchor.getBoundingClientRect()
  const current = { session: ++menuSession, id, anchor, anchorTop: top, web: props.platform !== 'darwin' }
  menu.value = current
  if (current.web) return
  const rows = menuCommands.value.map(({ title, icon, disabled, divider }) => ({ title, icon, disabled, divider }))
  let revision = 0
  let invalidated = false
  const stop = watch(menuCommands, (commands, previous) => {
    // Never reassign a visible row to a different command during tracking.
    if (menu.value !== current || rows.length !== commands.length ||
        rows.some((row, i) => row.title !== commands[i].title)) invalidated = true
    if (!invalidated && commands.every((cmd, i) => cmd.disabled === previous[i]?.disabled)) return
    const disabled = invalidated ? [] : commands.map(cmd => !!cmd.disabled)
    void DesktopService.UpdateQueueMenu(current.session, ++revision, disabled).catch(() => {})
  })
  const index = await DesktopService.OpenQueueMenu(current.session, right, top, bottom, rows).catch(() => -2)
  stop()
  if (invalidated && menu.value === current) menu.value = undefined
  if (menu.value !== current) return
  if (index === -2 || !Number.isInteger(index)) menu.value = { ...current, web: true }
  else if (rows[index]?.title === menuCommands.value[index]?.title) chooseCommand(index)
  else menu.value = undefined
}

function usableTotal(job: Job) {
  return job.total > 0 && (!job.estimated || job.total > job.bytes)
}

function indeterminate(job: Job) {
  return job.status === 'running' && (['muxing', 'publishing', 'attachments'].includes(job.stage) || transferring(job) && !usableTotal(job))
}

function progress(job: Job) {
  if (job.status === 'completed') return 100
  return usableTotal(job) ? Math.min(job.estimated ? 99 : 100, 100 * job.bytes / job.total) : 0
}

async function changeDirectory(job: Job) {
  await act(() => runTask(job, async () => {
    const directory = await DesktopService.ChooseDirectory(job.request.directory)
    if (directory) await DesktopService.ChangeDirectory(job.id, directory)
  }))
}

function mediaDetails(job: Job) {
  const content = job.request.content
  if (content === 'attachments') return '仅附件'
  const media = job.status === 'completed' ? job.result : job.playback
  if (!media) return ''
  const actual = Boolean(job.playback || media.progressive)
  const result: string[] = []
  if (actual ? content !== 'audio' : media.quality || media.codec) {
    result.push(media.quality ? qualityLabel(media.quality) : '画质未知', codecLabel(media.codec) || '源编码')
  }
  if (media.audioQuality) result.push(audioLabel(media.audioQuality))
  else if (actual && content !== 'video') result.push(media.progressive ? '源音轨' : '无独立音轨')
  if (job.request.container && content !== 'audio') result.push(job.request.container.toUpperCase())
  return result.join(' · ')
}

function statusTone(job: Job) {
  if (job.status === 'completed') return 'success'
  if (job.status === 'failed') return 'danger'
  if (job.status === 'running') return 'accent'
  return 'muted'
}

function summary(job: Job) {
  const label = labels[job.status === 'running' ? job.stage : job.status] ?? job.status
  if (job.status === 'completed') {
    const metadata = files.value[job.id]
    if (metadata?.available === false) return label + ' · 文件已移动或删除'
    const bytes = metadata?.size ?? job.result.size
    return bytes > 0 ? label + ' · ' + size(bytes) : label
  }
  if (!job.bytes && !job.total && !transferring(job)) return label
  const total = usableTotal(job)
    ? (job.estimated ? '约 ' : '') + megabytes(job.total) + ' MB' : '未知'
  return label + ' · ' + megabytes(job.bytes || 0) + ' MB / ' + total
}

function remaining(job: Job) {
  if (!transferring(job) || !(job.speed > 0 && job.total > job.bytes)) return ''
  const seconds = Math.ceil((job.total - job.bytes) / job.speed)
  if (seconds < 60) return '约剩 ' + seconds + ' 秒'
  const minutes = Math.ceil(seconds / 60)
  if (minutes < 60) return '约剩 ' + minutes + ' 分钟'
  return '约剩 ' + Math.floor(minutes / 60) + ' 小时' + (minutes % 60 ? ' ' + minutes % 60 + ' 分钟' : '')
}

function elapsed(job: Job) {
  if (!job.completedAt || !displayDate(job.created)) return ''
  const seconds = Math.floor((Date.parse(job.completedAt) - Date.parse(job.created)) / 1000)
  if (!(seconds > 0)) return ''
  const minutes = Math.floor(seconds / 60)
  return (minutes ? minutes + ' 分 ' : '') + seconds % 60 + ' 秒'
}

function displayDate(value?: string | null) {
  if (!value) return ''
  const date = new Date(value)
  return date.getTime() > 0 ? date.toLocaleString() : ''
}

function megabytes(bytes: number) {
  return (bytes / 1_000_000).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })
}
</script>

<template>
  <section class="queue-page" aria-label="下载队列" @keydown.esc="menu = undefined" @click="menu = undefined">
    <div class="queue-toolbar">
      <span v-if="batch" class="muted" role="status">{{ batchLabels[batch] }}</span>
      <span v-else-if="transfers" class="muted">下载中 {{ transfers }} 项</span>
      <div class="queue-actions" @click.capture="ignoreRepeatedClick">
        <QueueAction label="暂停全部" icon="pause" :disabled="batchBlocked || !jobs.some(canPause)" @click="act(() => runBatch('pause'))" />
        <QueueAction label="继续全部" icon="play" :disabled="batchBlocked || !jobs.some(job => job.status === 'paused')" @click="act(() => runBatch('resume'))" />
        <QueueAction label="队列操作" icon="more" :disabled="batchBlocked" aria-haspopup="true" :aria-expanded="menu?.id === 'all'" @click.stop="toggleMenu($event)" />
      </div>
    </div>
    <ActionMenu class="queue-menu" v-if="menu?.web" :key="menu.id" :anchor="menu.anchor" :items="menuCommands"
      @choose="chooseCommand" @close="menu = undefined" />
    <p v-if="error" role="alert" class="error">{{ error }}</p>
    <WarningDialog v-if="confirmation" :platform="platform" :title="confirmation.title" :message="confirmation.message"
      :target="confirmation.target" :confirm-label="confirmation.confirmLabel" :cancel-label="confirmation.cancelLabel"
      @cancel="confirmation = undefined" @confirm="active && act(confirmation.action)" />
    <EmptyState v-if="!jobs.length" page="queue" />
    <div v-else ref="list" class="queue-list" tabindex="-1" @scroll="onQueueScroll">
      <article v-for="job in jobs" :key="job.id" class="task-card" :data-status="job.status" :data-transferring="transferring(job)">
        <button class="task-toggle" :aria-expanded="expanded.has(job.id)" :aria-controls="'details-' + job.id"
          :aria-label="(expanded.has(job.id) ? '收起详情 ' : '展开详情 ') + job.title" @click="toggle(job.id)" />
        <div class="task-top">
          <div class="task-label">
            <strong :title="job.result.path || job.title">{{ job.result.path ? basename(job.result.path) : job.title }}</strong>
            <p v-if="mediaDetails(job)" class="muted">{{ mediaDetails(job) }}</p>
          </div>
          <div v-if="job.status !== 'stopping'" class="queue-actions task-actions" @click.capture="ignoreRepeatedClick" :aria-busy="busy(job.id)">
            <template v-if="job.status === 'completed'">
              <QueueAction label="打开文件" icon="open" :disabled="busy(job.id) || !files[job.id]?.available" @click="act(() => runTask(job, () => DesktopService.OpenResult(job.id, false)))" />
              <QueueAction label="文件操作" icon="more" :disabled="busy(job.id)" aria-haspopup="true" :aria-expanded="menu?.id === job.id" @click.stop="toggleMenu($event, job)" />
            </template>
            <template v-else>
              <QueueAction v-if="canPause(job)" label="暂停" icon="pause" :disabled="busy(job.id)" @click="taskAction(job, 'pause')" />
              <QueueAction v-if="job.status === 'paused'" label="继续" icon="play" :disabled="busy(job.id)" @click="taskAction(job, 'resume')" />
              <QueueAction v-if="canCancel(job)" label="取消" icon="cancel" :disabled="busy(job.id)" @click="confirmCancel(job)" />
              <button v-if="job.status === 'cancel-pending'" :disabled="busy(job.id)" @click="taskAction(job, 'cancel')">重试取消</button>
              <template v-if="job.status === 'failed'">
                <button :disabled="busy(job.id)" @click="taskAction(job, 'retry')">重试</button>
                <button :disabled="busy(job.id)" @click="changeDirectory(job)">换目录重试…</button>
              </template>
              <QueueAction v-if="job.status === 'failed' || job.status === 'canceled'" :label="job.status === 'failed' ? '移除失败任务' : '移除已取消任务'" icon="trash" :disabled="busy(job.id)" @click="remove(job)" />
            </template>
          </div>
        </div>
        <div class="progress" role="progressbar" :aria-label="job.title" :aria-valuenow="!indeterminate(job) && (usableTotal(job) || job.status === 'completed') ? Math.round(progress(job)) : undefined"
          :class="{ indeterminate: indeterminate(job) }">
          <span :style="{ width: `${progress(job)}%` }" />
        </div>
        <p class="task-metrics muted">
          <span class="task-status" :class="{ error: job.status === 'failed' }" :data-tone="statusTone(job)"><span class="status-dot" aria-hidden="true" />{{ summary(job) }}</span>
          <span v-if="transferring(job)"><span v-if="remaining(job)" title="按当前传输速度估算，不含混流时间">{{ remaining(job) }} · </span>{{ job.speed > 0 ? megabytes(job.speed) : '—' }} MB/s</span>
          <span v-else-if="job.status === 'completed'">{{ displayDate(job.completedAt ?? job.created) }}</span>
        </p>
        <p v-if="job.error" class="error task-error">{{ job.error }}</p>
        <div :id="'details-' + job.id" class="task-details" :inert="!expanded.has(job.id)">
          <div><dl>
            <template v-if="job.source || job.request.input"><dt>来源</dt><dd>{{ job.source || job.request.input }}</dd></template>
            <template v-if="job.request.page"><dt>分集</dt><dd>P{{ job.request.page }}</dd></template>
            <template v-if="job.request.input && job.request.content !== 'attachments'">
              <dt>下载器</dt><dd>{{ job.request.external?.endpoint ? '外部 Aria2' : '内建下载器' }}</dd>
            </template>
            <template v-if="displayDate(job.created)"><dt>入队时间</dt><dd>{{ displayDate(job.created) }}</dd></template>
            <template v-if="displayDate(job.completedAt)"><dt>完成时间</dt><dd>{{ displayDate(job.completedAt) }}</dd></template>
            <template v-if="elapsed(job)"><dt>入队至完成</dt><dd>{{ elapsed(job) }}</dd></template>
            <template v-if="job.result.path || job.request.directory">
              <dt>{{ job.result.path ? '成品' : '保存目录' }}</dt><dd>
                <button v-if="files[job.id]?.available" class="text-link" @click="reveal(job)">{{ job.result.path }} ↗</button>
                <button v-else-if="!job.result.path" class="text-link" @click="act(() => DesktopService.OpenDirectory(job.request.directory))">{{ job.request.directory }} ↗</button>
                <span v-else>{{ job.result.path }}</span>
              </dd>
            </template>
            <template v-if="job.result.attachments?.length">
              <dt>附件</dt>
              <dd class="attachment-list"><button v-for="(path, index) in job.result.attachments" :key="path" class="text-link attachment-pill" :title="path" @click="openAttachment(job, index)">{{ basename(path) }}</button></dd>
            </template>
            <template v-if="files[job.id]?.work">
              <dt>中转目录</dt><dd><button class="text-link" @click="act(() => DesktopService.OpenDirectory(files[job.id]?.work ?? ''))">{{ files[job.id]?.work }}</button></dd>
            </template>
          </dl></div>
        </div>
      </article>
    </div>
  </section>
</template>
