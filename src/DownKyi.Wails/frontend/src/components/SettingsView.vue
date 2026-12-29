<script setup lang="ts">
import { computed, nextTick, onUnmounted, ref, shallowRef, watch } from 'vue'
import type { Updates } from '../useUpdates'
import { Browser } from '@wailsio/runtime'
import { DesktopService } from '../../bindings/downkyinext.local/app'
import type { AboutInfo, SettingsDefaults } from '../../bindings/downkyinext.local/app/models'
import type { Settings } from '../../bindings/downkyinext.local/app/queue/models'
import { audioQualities, codecs, messageOf, qualities } from '../format'
import NamePreview from './NamePreview.vue'
import { resetSection, sectionIsDefault, type SettingsSection } from '../settingsReset'
import SettingCheckbox from './settings/SettingCheckbox.vue'
import SettingDropdown from './settings/SettingDropdown.vue'
import FontPicker from './settings/FontPicker.vue'
import SettingSwitch from './settings/SettingSwitch.vue'
import SettingTextInput from './settings/SettingTextInput.vue'
import SettingStatus from './SettingStatus.vue'
import SettingNumber from './SettingNumber.vue'
import SpeedLimit from './SpeedLimit.vue'
import WarningDialog from './WarningDialog.vue'
import { useFluentSettings } from '../fluent/settingsFluent'
import { useCrossfade } from '../useCrossfade'
import { useSlidingIndicator } from '../fluent/useSlidingIndicator'
import '../fluent/settings-fluent.css'

const emit = defineEmits<{ modal: [open: boolean] }>()
const tabs = ['常规', '网络', '视频', '弹幕', '关于'] as const
type SettingsTab = typeof tabs[number]
const props = defineProps<{
  active: boolean
  settings: Settings
  platform: string
  fonts: string[]
  buildInfo?: AboutInfo
  updates: Updates
  requestedSection?: { section: '软件更新' | '视频', seq: number }
}>()
const githubURL = 'https://github.com/OCote5721/DownkyiNext'
const tab = ref<SettingsTab>('常规')
const tabDir = ref<'from-right' | 'from-left' | ''>('')
const mountedTabs = ref(new Set<SettingsTab>(['常规']))
const resetCount = ref(0)
const settingsPage = ref<HTMLElement>()
const updateGroup = ref<HTMLElement>()
const settingsNav = ref<HTMLElement>()
const settingsIndicator = ref<HTMLElement>()
const paneRefs = new Map<SettingsTab, HTMLElement>()
const leavingTab = useCrossfade(tab, key => paneRefs.get(key),
  () => (props.platform === 'darwin' && props.active ? 'fade' : false), 150)
function setPaneRef(name: SettingsTab, el: unknown) {
  if (el instanceof HTMLElement) paneRefs.set(name, el)
  else paneRefs.delete(name)
}
function channelTone(channel?: string) {
  const upper = (channel ?? '').trim().toUpperCase()
  if (upper.startsWith('BETA')) return 'beta'
  if (upper === 'RELEASE') return 'release'
  return 'dev'
}
useSlidingIndicator(
  settingsNav,
  settingsIndicator,
  () => tabs.indexOf(tab.value),
  () => props.platform === 'windows' && props.active,
  12,
)
const settings = ref<Settings>(copySettings(props.settings))
const { useFluent } = useFluentSettings(() => props.platform, () => settings.value.theme, settingsPage)
const engine = ref(props.settings.engine)
const external = ref({ ...props.settings.external })
const proxyEnabled = ref(Boolean(props.settings.network.proxyURL))
const proxyAddress = ref(props.settings.network.proxyURL)
const defaults = ref<SettingsDefaults>()
const feedback = ref('')
const animateFeedback = ref(true)
const failed = ref(false)
type Field = 'directory' | 'transferDir' | 'ffmpeg' | 'rpc' | 'proxy' | 'notifications'
type Status = { message: string, error?: boolean, pending?: boolean }
const authorizing = ref(false)
const diagnostics = ref<Status>()
async function exportDiagnostics() {
  if (diagnostics.value?.pending) return
  diagnostics.value = { pending: true, message: '请选择保存位置…' }
  try {
    const saved = await DesktopService.ExportDiagnostics()
    diagnostics.value = saved ? { message: '已将脱敏诊断日志保存到本机' } : undefined
  } catch (err) {
    diagnostics.value = { message: messageOf(err), error: true }
  }
}
const directoryDraft = ref<string>()
const statuses = ref<Partial<Record<Field, Status>>>({})
watch(() => settings.value.ffmpegPath, () => { delete statuses.value.ffmpeg })
watch([proxyEnabled, proxyAddress], () => { delete statuses.value.proxy })
const fileManager = computed(() => props.platform === 'darwin' ? '在 Finder 中打开' : '在文件管理器中打开')
const includesVideo = computed(() => ['both', 'video'].includes(settings.value.content))
const includesAudio = computed(() => ['both', 'audio'].includes(settings.value.content))
const tracks = computed(() => [settings.value.attachments.subtitle, settings.value.attachments.danmaku])
const containerOptions = [{ value: 'mkv', label: 'MKV' }, { value: 'mp4', label: 'MP4' }] as const
const clipboardOptions = [{ value: 'off', label: '不处理' }, { value: 'fill', label: '填入搜索框' }, { value: 'parse', label: '自动解析' }] as const
const parseScopeOptions = [{ value: 'selected', label: '所选分集' }, { value: 'all', label: '全部分集' }] as const
const quitOptions = [{ value: false, label: '无操作' }, { value: true, label: '退出应用' }] as const
const themeOptions = [{ value: 'system', label: '跟随系统' }, { value: 'light', label: '浅色' }, { value: 'dark', label: '深色' }] as const
const uiFamily = computed(() => {
  const value = settings.value.uiFont
  if (value === 'noto-sans-sc') return ['Noto Sans SC', 'Noto Sans CJK SC'].find(name => props.fonts.includes(name)) ?? ''
  return value.startsWith('family:') ? value.slice(7) : ''
})
const engineOptions = [{ value: 'built-in', label: '内建下载器' }, { value: 'aria2', label: '外部 Aria2' }] as const
const allocationOptions = [
  { value: '', label: '引擎默认' }, { value: 'none', label: '无' }, { value: 'prealloc', label: '预分配' },
  { value: 'falloc', label: '快速分配' }, { value: 'trunc', label: '调整长度' },
] as const
const qualityOptions = qualities.map(([value, label]) => ({ value, label }))
const codecOptions = codecs.map(([value, label]) => ({ value, label }))
const audioQualityOptions = audioQualities.map(([value, label]) => ({ value, label }))
const contentOptions = [
  { value: 'both', label: '视频与音频' }, { value: 'audio', label: '仅音频' },
  { value: 'video', label: '仅视频' }, { value: 'attachments', label: '仅附件' },
] as const
const subtitleOptions = computed(() => [
  { value: settings.value.attachments.subtitle === 'none' ? 'none' : '', label: '无' },
  { value: 'srt', label: 'SRT' }, { value: 'ass', label: 'ASS' },
])
const danmakuOptions = computed(() => [
  { value: settings.value.attachments.danmaku === 'none' ? 'none' : '', label: '无' },
  { value: 'ass', label: 'ASS' }, { value: 'srt', label: 'SRT' },
])
const layoutOptions = [{ value: true, label: '避免同轨重叠' }, { value: false, label: '允许同轨重叠' }] as const
const userAgentInput = computed({
  get: () => settings.value.network.userAgent === defaults.value?.userAgent ? '' : settings.value.network.userAgent,
  set: value => { settings.value.network.userAgent = value },
})
const rpcAddress = computed({
  get: () => external.value.endpoint === defaults.value?.rpcEndpoint ? '' : external.value.endpoint,
  set: value => { external.value.endpoint = value },
})
const sharedDirectoryHint = computed(() => {
  try {
    const host = new URL(rpcAddress.value || defaults.value?.rpcEndpoint || '').hostname
    if (['127.0.0.1', '[::1]', 'localhost'].includes(host)) return settings.value.transferDir || defaults.value?.transferDir
  } catch {
    // The hint should stay useful during address edits.
  }
  return '服务器上的共享目录绝对路径'
})
const customResolution = computed(() => {
  const style = settings.value.attachments.style
  return style.customResolution ?? (style.width !== 1920 || style.height !== 1080)
})
let pendingSaves = 0
const committedSettings = shallowRef(copySettings(props.settings))
const patternDraft = ref<string>()
const namingGroup = ref<HTMLDivElement>()
const confirmingReset = ref<SettingsSection>()
watch(confirmingReset, value => emit('modal', !!value))
const savedExternal = ref(false)
let savedTimer: ReturnType<typeof setTimeout>
let resetTimer: ReturnType<typeof setTimeout>
let prewarmTimer: ReturnType<typeof setTimeout> | undefined
onUnmounted(() => {
  clearTimeout(savedTimer)
  clearTimeout(resetTimer)
  clearTimeout(prewarmTimer)
})
function schedulePrewarm() {
  if (mountedTabs.value.size === tabs.length) return
  clearTimeout(prewarmTimer)
  prewarmTimer = setTimeout(() => {
    if (!props.active) return
    for (const item of tabs) mountedTabs.value.add(item)
  }, 250)
}
const resetting = ref(false)
const savingExternal = ref(false)
const externalDirty = computed(() => {
  const saved = committedSettings.value
  if (engine.value !== 'aria2') return false
  if (saved.engine !== engine.value) return true
  const draft = rpcSettings()
  const original = { ...saved.external, endpoint: saved.external.endpoint || defaults.value?.rpcEndpoint || '' }
  return (Object.keys(draft) as (keyof typeof draft)[]).some(key => draft[key] !== original[key])
})
watch([engine, external], () => {
  delete statuses.value.rpc
  savedExternal.value = false
}, { deep: true })
const canReset = computed(() => {
  const initial = defaults.value?.initial
  if (!initial || authorizing.value || tab.value === '关于' || resetting.value || savingExternal.value) return false
  if (tab.value === '网络' && (externalDirty.value || proxyEnabled.value || proxyAddress.value ||
    (Object.keys(external.value) as (keyof typeof external.value)[]).some(key => external.value[key] !== initial.external[key]))) return true
  return !sectionIsDefault(tab.value, settings.value, initial)
})
watch([tab, () => props.active], () => { confirmingReset.value = undefined })
let lastSave: Promise<unknown> = Promise.resolve()
let savedSignature = JSON.stringify(props.settings)
watch(() => props.settings, (value, previous) => {
  const signature = JSON.stringify(value)
  if (signature === savedSignature) return
  savedSignature = signature
  if (!pendingSaves) {
    settings.value = copySettings(value)
    committedSettings.value = copySettings(value)
  }
  if (!pendingSaves && value.engine !== previous.engine) engine.value = value.engine
  if (!pendingSaves && JSON.stringify(value.external) !== JSON.stringify(previous.external)) external.value = { ...value.external }
  if (value.network.proxyURL !== previous.network.proxyURL && value.network.proxyURL) {
    proxyEnabled.value = true
    proxyAddress.value = value.network.proxyURL
  }
})
watch(() => props.requestedSection?.seq, () => {
  const target = props.requestedSection?.section
  if (target === '软件更新') selectTab('常规', updateGroup.value)
  else if (target) selectTab(target)
})
watch(() => props.active, active => {
  if (!active) {
    clearTimeout(prewarmTimer)
    tabDir.value = ''
    return
  }
  schedulePrewarm()
  void DesktopService.SettingsDefaults().then(value => { defaults.value = value }).catch(error => {
    failed.value = true
    animateFeedback.value = true
    feedback.value = messageOf(error)
  })
}, { flush: 'post', immediate: true })

function copySettings(value: Settings): Settings {
  return { ...value, network: { ...value.network }, external: { ...value.external }, attachments: { ...value.attachments, style: { ...value.attachments.style } } }
}

function selectTab(item: SettingsTab, anchor?: HTMLElement) {
  mountedTabs.value.add(item)
  const prev = tab.value
  if (item !== prev) {
    tabDir.value = tabs.indexOf(item) > tabs.indexOf(prev) ? 'from-right' : 'from-left'
  }
  tab.value = item
  animateFeedback.value = false
  feedback.value = ''
  void nextTick(() => {
    const pane = paneRefs.get(item)
    if (!pane || tab.value !== item) return
    if (anchor) anchor.scrollIntoView({ block: 'center' })
    else pane.scrollTop = 0
  })
}

async function run(action: () => Promise<void>, field?: Field) {
  if (field) delete statuses.value[field]
  failed.value = false
  feedback.value = ''
  try {
    await action()
  } catch (error) {
    if (field) statuses.value[field] = { message: messageOf(error), error: true }
    else {
      failed.value = true
      animateFeedback.value = true
      feedback.value = messageOf(error)
    }
  }
}

async function save(update: Partial<Settings> = {}, field?: Field) {
  const next = copySettings({ ...settings.value, ...update })
  settings.value = copySettings(next)
  let saved = false
  pendingSaves++
  const commit = lastSave.then(async () => {
    await DesktopService.SaveSettings(next)
    committedSettings.value = next
    saved = true
  })
  lastSave = commit.catch(() => {})
  await run(async () => {
    try {
      await commit
    } catch (error) {
      if (pendingSaves === 1) settings.value = copySettings(committedSettings.value)
      throw error
    }
  }, field)
  pendingSaves--
  return saved
}

async function changeNotifications(enabled: boolean) {
  if (authorizing.value) return
  authorizing.value = enabled
  delete statuses.value.notifications
  try {
    if (enabled) await DesktopService.RequestDownloadNotifications()
    await save({ downloadNotifications: enabled }, 'notifications')
  } catch (err) {
    statuses.value.notifications = { message: messageOf(err), error: true }
  } finally {
    authorizing.value = false
  }
}

function updateProxy() {
  const proxyURL = proxyEnabled.value ? proxyAddress.value.trim() : ''
  if (proxyURL === settings.value.network.proxyURL) return
  void save({ network: { ...settings.value.network, proxyURL } }, 'proxy')
}

function updateEngine() {
  if (engine.value === 'built-in') {
    void save({ engine: 'built-in' })
  }
}

function rpcSettings() {
  return { ...external.value, endpoint: external.value.endpoint || defaults.value?.rpcEndpoint || '' }
}

async function saveExternal() {
  savingExternal.value = true
  const ok = await save({ engine: 'aria2', external: rpcSettings() }, 'rpc')
  if (ok && !externalDirty.value) {
    savedExternal.value = true
    clearTimeout(savedTimer)
    savedTimer = setTimeout(() => { savedExternal.value = false }, 2400)
  }
  savingExternal.value = false
}

async function restoreDefaults() {
  const section = confirmingReset.value
  confirmingReset.value = undefined
  const initial = defaults.value?.initial
  if (!section || !initial || !props.active || section !== tab.value || !canReset.value) return
  resetting.value = true
  const ok = await save(resetSection(section, settings.value, initial))
  resetting.value = false
  if (!ok) return
  resetCount.value++
  if (section === '网络') {
    engine.value = initial.engine
    external.value = { ...initial.external }
    proxyEnabled.value = false
    proxyAddress.value = ''
    delete statuses.value.proxy
    delete statuses.value.rpc
    delete statuses.value.transferDir
  }
  if (section === '视频') delete statuses.value.ffmpeg
  if (section === '常规') { delete statuses.value.directory; delete statuses.value.notifications }
  if (section === tab.value) {
    animateFeedback.value = true
    feedback.value = '已恢复「' + section + '」默认设置'
    clearTimeout(resetTimer)
    resetTimer = setTimeout(() => { if (!failed.value) feedback.value = '' }, 2400)
  }
}

async function testTool(tool: 'rpc' | 'ffmpeg') {
  if (statuses.value[tool]?.pending) return
  statuses.value[tool] = { pending: true, message: tool === 'rpc' ? '正在连接…' : '正在检查 FFmpeg…' }
  const request = statuses.value[tool]
  // Ignore results for a path or connection that has since been edited.
  try {
    const message = tool === 'rpc'
      ? await DesktopService.TestRPC(rpcSettings())
      : await DesktopService.TestFFmpeg(settings.value.ffmpegPath)
    if (statuses.value[tool] === request) statuses.value[tool] = { message }
  } catch (error) {
    if (statuses.value[tool] === request) statuses.value[tool] = { message: messageOf(error), error: true }
  }
}

function hasTrack(value: string) {
  return value === 'ass' || value === 'srt'
}

function setResolution(checked: boolean) {
  if (customResolution.value === checked) return
  settings.value.attachments.style.customResolution = checked
  void save()
}

function chooseTransferDirectory() {
  void run(async () => {
    const path = await DesktopService.ChooseDirectory(settings.value.transferDir || defaults.value?.transferDir || '')
    if (path) await save({ transferDir: path }, 'transferDir')
  }, 'transferDir')
}

function savePathOrPattern(raw: string, field: 'directory' | 'namePattern') {
  const value = raw.trim()
  if (field === 'directory') directoryDraft.value = undefined
  else patternDraft.value = undefined
  const next = field === 'directory' ? value || defaults.value?.directory || committedSettings.value.directory : value
  if (next === settings.value[field]) return
  void save({ [field]: next }, field === 'directory' ? field : undefined)
}

function saveFont(raw: string) {
  const font = raw.trim()
  if (font === settings.value.attachments.style.font) return
  if (!font && settings.value.attachments.style.font === defaults.value?.danmakuFont) return
  settings.value.attachments.style.font = font
  void save()
}

function browseDirectory() {
  void run(async () => {
    const path = await DesktopService.ChooseDirectory(settings.value.directory)
    if (path) await save({ directory: path }, 'directory')
  }, 'directory')
}
</script>

<template>
  <section ref="settingsPage" class="settings-page" aria-label="设置">
    <nav ref="settingsNav" class="settings-tabs" :style="{ '--tab-index': tabs.indexOf(tab), '--tabs': tabs.length }" aria-label="设置分类">
      <button v-for="item in tabs" :key="item" :class="{ selected: tab === item }" :aria-current="tab === item ? 'true' : undefined" @click="selectTab(item)">{{ item }}<span
          v-if="item === '网络' && externalDirty" class="unsaved-dot" title="Aria2 设置未保存" aria-hidden="true" /></button>
      <span v-if="platform === 'windows'" ref="settingsIndicator" class="nav-indicator" aria-hidden="true" />
    </nav>
    <Transition name="notice" :css="animateFeedback">
      <p v-if="feedback" class="settings-status" :class="failed ? 'error' : 'success'" role="status">{{ feedback }}</p>
    </Transition>
    <div v-if="mountedTabs.has('常规')" v-show="tab === '常规' || leavingTab === '常规'" :ref="el => setPaneRef('常规', el)"
      class="settings-scroll" :data-slide="tabDir || undefined" tabindex="-1" :inert="resetting || leavingTab === '常规'">
        <h2>保存位置与格式</h2>
        <div class="settings-group">
          <SettingTextInput
            :use-fluent="useFluent"
            label="下载目录"
            :model-value="directoryDraft ?? (settings.directory === defaults?.directory ? '' : settings.directory)"
            :placeholder="defaults?.directory"
            :input-title="directoryDraft || settings.directory"
            path-field
            @input="directoryDraft = $event; delete statuses.directory"
            @blur="directoryDraft = undefined"
            @change="savePathOrPattern($event, 'directory')"
          />
          <div class="setting-row button-row"><button @click="browseDirectory">选择下载目录…</button><button @click="run(() => DesktopService.OpenDirectory(settings.directory), 'directory')">{{ fileManager }}</button></div>
          <SettingStatus :status="statuses.directory" />
          <SettingSwitch :use-fluent="useFluent" label="直接使用下载目录" v-model="settings.directFolder"
            :title="platform === 'windows' ? '关闭时，手动下载到系统下载目录仍会直接保存，其他目录需确认。自动下载需要开启此项。' : undefined" @change="save()" />
          <SettingDropdown label="封装格式" v-model="settings.container" :options="containerOptions" @change="save()" />
        </div>
        <h2>剪贴板与解析</h2>
        <div class="settings-group">
          <SettingDropdown label="复制 B 站链接时" v-model="settings.clipboard" :options="clipboardOptions" @change="save()" />
          <SettingSwitch :use-fluent="useFluent" label="获取视频详情后自动解析播放流" v-model="settings.autoParse" @change="save()" />
          <SettingDropdown label="默认解析范围" v-model="settings.parseScope" :options="parseScopeOptions" @change="save()" />
          <SettingSwitch :use-fluent="useFluent" label="解析完成后自动下载" v-model="settings.autoDownload" @change="save()" />
        </div>
        <h2>下载完成</h2>
        <div class="settings-group">
          <SettingSwitch :use-fluent="useFluent" label="下载完成或失败时通知" title="按批次汇总，只显示保存成功和失败的数量"
            :model-value="authorizing || settings.downloadNotifications" :disabled="authorizing" @change="changeNotifications" />
          <SettingStatus :status="statuses.notifications" />
          <SettingDropdown label="全部保存成功后" v-model="settings.quitWhenDone" :options="quitOptions" @change="save()" />
        </div>
        <h2>外观</h2>
        <div class="settings-group">
          <SettingDropdown label="主题" v-model="settings.theme" :options="themeOptions" @change="save()" />
          <SettingSwitch :use-fluent="useFluent" :label="platform === 'windows' ? '在任务栏显示下载进度' : '在 Dock 显示下载进度'"
            v-model="settings.showSystemProgress" @change="save()" />
          <FontPicker v-if="platform === 'windows'" label="界面字体" default-label="系统默认" :fonts="fonts"
            :active="active && tab === '常规'" :family="uiFamily" @change="save({ uiFont: $event ? 'family:' + $event : 'system' })" />
        </div>
        <h2>软件更新</h2>
        <div ref="updateGroup" class="settings-group">
          <SettingDropdown label="更新源" model-value="github" :options="[{ value: 'github', label: 'GitHub' }]" />
          <SettingSwitch :use-fluent="useFluent" label="自动检查更新" title="启动后和持续运行期间每 24 小时检查 GitHub 发布页"
            v-model="settings.autoUpdateCheck" @change="save()" />
          <div class="setting-row">
            <span role="status">
              <template v-if="updates.checked && !updates.tag && !updates.error && !updates.pending">没有可用的更新</template>
              <template v-else>当前版本 {{ buildInfo?.version }}</template>
            </span>
            <button :disabled="updates.pending" @click="updates.check">{{ updates.pending ? '正在检查…' : '检查更新' }}</button>
          </div>
          <div v-if="updates.tag" class="setting-row">
            <span>{{ updates.preview ? '更新测试' : '发现新版本' }} {{ updates.tag }}</span>
            <button class="primary" @click="updates.open" :disabled="updates.pending">查看更新</button>
          </div>
          <SettingStatus v-if="updates.error" :status="{ error: true, message: updates.error }" />
        </div>
        <h2>问题反馈</h2>
        <div class="settings-group">
          <div class="setting-row">
            <span class="muted">日志仅保存在本机，不会自动上传</span>
            <button :disabled="diagnostics?.pending" title="包含运行环境、任务统计和最近 100 条脱敏事件"
              @click="exportDiagnostics">导出脱敏日志…</button>
          </div>
          <SettingStatus :status="diagnostics" />
        </div>
        <div class="reset-section">
          <button :disabled="!canReset" @click="confirmingReset = '常规'">恢复「常规」默认设置…</button>
        </div>
    </div>
    <div v-if="mountedTabs.has('网络')" v-show="tab === '网络' || leavingTab === '网络'" :ref="el => setPaneRef('网络', el)"
      class="settings-scroll" :data-slide="tabDir || undefined" tabindex="-1" :inert="resetting || leavingTab === '网络'">
        <h2>请求</h2>
        <div class="settings-group">
          <label class="setting-row" title="向 B 站发送请求时使用的客户端标识，留空使用默认值。">User-Agent
            <span class="user-agent-field">
              <input v-model.trim="userAgentInput" :placeholder="defaults?.userAgent" :title="userAgentInput || defaults?.userAgent" spellcheck="false" @change="save()" />
              <span v-if="!userAgentInput.trim() && defaults?.userAgent" class="user-agent-placeholder" aria-hidden="true">{{ defaults.userAgent }}</span>
            </span>
          </label>
        </div>
        <h2>HTTP 代理</h2>
        <div class="settings-group">
          <SettingSwitch :use-fluent="useFluent" label="对 B 站接口和内建下载器使用代理" v-model="proxyEnabled" @change="updateProxy" />
          <SettingTextInput
            v-if="proxyEnabled"
            :use-fluent="useFluent"
            label="代理地址"
            v-model="proxyAddress"
            placeholder="使用环境代理或直连"
            :spellcheck="false"
            @change="updateProxy"
          />
          <SettingStatus :status="statuses.proxy" />
        </div>
        <h2>下载器</h2>
        <div class="settings-group">
          <SettingNumber v-model="settings.parallel" label="同时下载任务数" :min="1" :max="6" @change="save()" :active="active && tab === '网络'" :reset-key="resetCount" />
          <SettingDropdown label="音视频下载器" v-model="engine" :options="engineOptions" @change="updateEngine" />
          <SpeedLimit v-if="engine === 'built-in'" v-model="settings.network.speedKiB" label="内建下载器总限速"
            :maxKiB="1048576" :active="active && tab === '网络'" :reset-key="resetCount" @change="save()" />
          <SettingTextInput
            :use-fluent="useFluent"
            label="本机中转目录"
            v-model="settings.transferDir"
            :placeholder="defaults?.transferDir"
            :input-title="settings.transferDir || defaults?.transferDir"
            path-field
            trim
            @input="delete statuses.transferDir"
            @change="save({}, 'transferDir')"
          />
          <div class="setting-row button-row">
            <button @click="chooseTransferDirectory">更改中转目录…</button>
            <button @click="run(() => DesktopService.OpenTransferDirectory(settings.transferDir), 'transferDir')">{{ fileManager }}</button>
            <button :disabled="!settings.transferDir" @click="save({ transferDir: '' }, 'transferDir')">恢复默认</button>
          </div>
          <SettingStatus :status="statuses.transferDir" />
          <template v-if="engine === 'aria2'">
            <SettingTextInput
              :use-fluent="useFluent"
              label="RPC 地址"
              title="用于连接 Aria2 的 JSON-RPC 服务，留空使用本机默认地址。"
              v-model="rpcAddress"
              :placeholder="defaults?.rpcEndpoint"
              trim
            />
            <SettingTextInput
              :use-fluent="useFluent"
              label="RPC 密钥"
              :placeholder="platform === 'windows' ? '未设置' : undefined"
              v-model="external.secret"
              type="password"
              autocomplete="off"
            />
            <SettingTextInput
              :use-fluent="useFluent"
              label="Aria2 端共享目录"
              title="远程 Aria2 访问本机中转目录时使用的对应路径。"
              v-model="external.remoteDirectory"
              :placeholder="sharedDirectoryHint"
              :input-title="external.remoteDirectory || sharedDirectoryHint"
              path-field
              trim
            />
            <SettingNumber v-model="external.split" label="单文件分片数" :min="0" :max="16" automatic="引擎默认" :active="active && tab === '网络'" :reset-key="resetCount" />
            <SpeedLimit v-model="external.speedKiB" label="单文件限速" :active="active && tab === '网络'" :reset-key="resetCount" />
            <SettingDropdown
              label="文件预分配"
              title="控制 Aria2 在下载前如何分配磁盘空间。"
              v-model="external.allocation"
              :options="allocationOptions"
            />
            <SettingTextInput
              :use-fluent="useFluent"
              label="Aria2 下载代理"
              title="只影响 Aria2 下载，不影响 B 站接口请求。"
              v-model="external.proxy"
              placeholder="使用 Aria2 的代理设置"
              trim
            />
            <div class="setting-row button-row">
              <button :disabled="statuses.rpc?.pending" @click="testTool('rpc')">测试 RPC 连接</button>
              <button class="primary" :disabled="!externalDirty || savingExternal" @click="saveExternal">保存下载器设置</button>
              <Transition name="notice">
                <span v-if="savingExternal || externalDirty || savedExternal" class="muted" role="status">{{ savingExternal ? '正在保存…' : externalDirty ? '尚未保存' : '已保存' }}</span>
              </Transition>
            </div>
            <SettingStatus :status="statuses.rpc" />
          </template>
        </div>
        <div class="reset-section">
          <button :disabled="!canReset" @click="confirmingReset = '网络'">恢复「网络」默认设置…</button>
        </div>
    </div>
    <div v-if="mountedTabs.has('视频')" v-show="tab === '视频' || leavingTab === '视频'" :ref="el => setPaneRef('视频', el)"
      class="settings-scroll" :data-slide="tabDir || undefined" tabindex="-1" :inert="resetting || leavingTab === '视频'">
        <h2>FFmpeg</h2>
        <div class="settings-group">
          <SettingTextInput
            :use-fluent="useFluent"
            label="FFmpeg 路径"
            v-model="settings.ffmpegPath"
            :placeholder="defaults?.ffmpegPath || '未检测到 FFmpeg'"
            :input-title="settings.ffmpegPath || defaults?.ffmpegPath"
            path-field
            trim
            @change="save({}, 'ffmpeg')"
          />
          <div class="setting-row button-row">
            <button @click="run(async () => { const path = await DesktopService.ChooseFFmpeg(); if (path) await save({ ffmpegPath: path }, 'ffmpeg') }, 'ffmpeg')">选择可执行文件…</button>
            <button :disabled="!settings.ffmpegPath" @click="save({ ffmpegPath: '' }, 'ffmpeg')">恢复自动检测</button>
            <button :disabled="statuses.ffmpeg?.pending" @click="testTool('ffmpeg')">测试 FFmpeg</button>
          </div>
          <SettingStatus :status="statuses.ffmpeg" />
        </div>
        <h2>画质与下载内容</h2>
        <div class="settings-group">
          <SettingDropdown label="画质" v-model="settings.quality" :options="qualityOptions" @change="save()" />
          <SettingDropdown label="优先编码" v-model="settings.codec" :options="codecOptions" @change="save()" />
          <SettingDropdown label="音质" v-model="settings.audio" :options="audioQualityOptions" :disabled="!includesAudio" @change="save()" />
          <div class="setting-row button-row"><button @click="save({ quality: 120, codec: 7, audio: 30280 })">恢复原版画质、编码和音质</button></div>
          <SettingDropdown label="音视频" v-model="settings.content" :options="contentOptions" @change="save()" />
          <SettingSwitch :use-fluent="useFluent" label="保存封面" v-model="settings.attachments.cover" @change="save()" />
        </div>
        <h2>字幕与弹幕</h2>
        <div class="settings-group">
          <SettingDropdown label="字幕" v-model="settings.attachments.subtitle" :options="subtitleOptions" @change="save()" />
          <SettingDropdown label="弹幕" v-model="settings.attachments.danmaku" :options="danmakuOptions" @change="save()" />
          <template v-if="includesVideo && settings.container === 'mkv'">
            <SettingCheckbox label="将字幕封装进 MKV" v-model="settings.attachments.embedSubtitle" :disabled="!hasTrack(tracks[0])" @change="save()" />
            <SettingCheckbox label="将弹幕封装进 MKV" v-model="settings.attachments.embedDanmaku" :disabled="!hasTrack(tracks[1])" @change="save()" />
          </template>
          <div v-else-if="includesVideo && settings.container === 'mp4' && tracks.some(hasTrack)" class="setting-row muted">MP4 下载任务将字幕和弹幕保存为独立文件。</div>
          <div v-if="settings.attachments.danmaku === 'srt'" class="setting-row muted">SRT 弹幕仅保留文字和时间。</div>
        </div>
        <h2>文件命名</h2>
        <div class="settings-group" ref="namingGroup">
          <SettingTextInput
            :use-fluent="useFluent"
            label="命名模板"
            :model-value="patternDraft ?? (settings.namePattern === defaults?.namePattern ? '' : settings.namePattern)"
            :placeholder="defaults?.namePattern"
            @focus="namingGroup?.scrollIntoView({ block: 'nearest' })"
            @input="patternDraft = $event"
            @blur="patternDraft = undefined"
            @change="savePathOrPattern($event, 'namePattern')"
          />
          <NamePreview :pattern="patternDraft ?? settings.namePattern" :content="settings.content" :container="settings.container" />
          <div class="setting-row setting-note muted">{id} 视频编号 · {title} 主标题 · {part} 分集标题 · {number} 序号 · {partSuffix} 分集后缀 · {av} AV 号 · {bv} BV 号 · {cid} CID</div>
          <div class="setting-row button-row"><button @click="save({ namePattern: '' })">恢复默认模板</button></div>
        </div>
        <div class="reset-section">
          <button :disabled="!canReset" @click="confirmingReset = '视频'">恢复「视频」默认设置…</button>
        </div>
    </div>
    <div v-if="mountedTabs.has('弹幕')" v-show="tab === '弹幕' || leavingTab === '弹幕'" :ref="el => setPaneRef('弹幕', el)"
      class="settings-scroll" :data-slide="tabDir || undefined" tabindex="-1" :inert="resetting || leavingTab === '弹幕'">
        <h2>显示内容</h2>
        <div class="settings-group">
          <SettingSwitch :use-fluent="useFluent" label="过滤顶部弹幕" :model-value="!settings.attachments.style.top" @change="settings.attachments.style.top = !$event; save()" />
          <SettingSwitch :use-fluent="useFluent" label="过滤底部弹幕" :model-value="!settings.attachments.style.bottom" @change="settings.attachments.style.bottom = !$event; save()" />
          <SettingSwitch :use-fluent="useFluent" label="过滤滚动弹幕" :model-value="!settings.attachments.style.scrolling" @change="settings.attachments.style.scrolling = !$event; save()" />
        </div>
        <h2>字幕画布</h2>
        <div class="settings-group">
          <SettingSwitch :use-fluent="useFluent" label="自定义分辨率" :model-value="customResolution" @change="setResolution" />
          <template v-if="customResolution">
            <SettingNumber v-model="settings.attachments.style.width" label="宽度" :min="320" :max="7680" :active="active && tab === '弹幕'" :reset-key="resetCount" @change="save()" />
            <SettingNumber v-model="settings.attachments.style.height" label="高度" :min="180" :max="4320" :active="active && tab === '弹幕'" :reset-key="resetCount" @change="save()" />
          </template>
          <FontPicker v-if="platform === 'windows'" label="字体" default-label="弹幕默认" :fonts="fonts" preserve-missing
            :active="active && tab === '弹幕'" :family="settings.attachments.style.font === defaults?.danmakuFont ? '' : settings.attachments.style.font"
            @change="saveFont" />
          <SettingTextInput v-else
            :use-fluent="useFluent"
            label="字体"
            :model-value="settings.attachments.style.font === defaults?.danmakuFont ? '' : settings.attachments.style.font"
            :placeholder="defaults?.danmakuFont"
            @change="saveFont"
          />
          <SettingNumber v-model="settings.attachments.style.fontSize" label="字号" :min="12" :max="120" @change="save()" :active="active && tab === '弹幕'" :reset-key="resetCount" />
          <SettingNumber v-model="settings.attachments.style.rows" label="弹幕行数" :min="0" :max="80" automatic="自动" @change="save()" :active="active && tab === '弹幕'" :reset-key="resetCount" />
          <SettingDropdown label="布局" v-model="settings.attachments.style.avoidOverlap" :options="layoutOptions" @change="save()" />
        </div>
        <div class="reset-section">
          <button :disabled="!canReset" @click="confirmingReset = '弹幕'">恢复「弹幕」默认设置…</button>
        </div>
    </div>
    <div v-if="mountedTabs.has('关于')" v-show="tab === '关于' || leavingTab === '关于'" :ref="el => setPaneRef('关于', el)"
      class="settings-scroll about-page" :data-slide="tabDir || undefined" tabindex="-1" :inert="resetting || leavingTab === '关于'">
        <div class="about-heading">
          <img src="/DownKyi.png" alt="" width="80" height="80" />
          <h2>DownKyi Next</h2>
          <div v-if="buildInfo" class="version-row">
            <strong>{{ buildInfo.version }}</strong><span class="channel" :data-channel="channelTone(buildInfo.channel)">{{ buildInfo.channel }}</span><span class="muted">Build {{ buildInfo.build }}</span>
          </div>
        </div>
        <p class="about-credit muted">基于 leiurayer 的 DownKyi 1.6.1 重构<br />独立维护</p>
        <div class="about-links">
          <button class="text-link" :disabled="!githubURL" :title="githubURL || '链接暂未配置'"
            @click="run(() => Browser.OpenURL(githubURL))">GitHub</button>
          <span class="muted" aria-hidden="true">·</span>
          <button class="text-link" title="GNU General Public License v3.0" @click="run(() => Browser.OpenURL('https://www.gnu.org/licenses/gpl-3.0.en.html'))">开源许可 (GPL-3.0)</button>
        </div>
    </div>
    <WarningDialog v-if="confirmingReset" :platform="platform" :title="`恢复「${confirmingReset}」默认设置？`"
      :message="confirmingReset === '网络' ? '将清除代理、Aria2 密钥和未保存的下载器设置。其他分类保持不变。' : '此分类的设置将恢复为默认值。其他分类保持不变。'"
      confirm-label="恢复默认" @cancel="confirmingReset = undefined" @confirm="restoreDefaults" />
  </section>
</template>
