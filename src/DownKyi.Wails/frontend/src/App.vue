<script setup lang="ts">
import { computed, provide, onMounted, onUnmounted, ref, watch } from 'vue'
import { Events } from '@wailsio/runtime'
import { DesktopService } from '../bindings/downkyinext.local/app'
import type { Account } from '../bindings/downkyinext.local/app/download/models'
import type { BuildInfo } from '../bindings/downkyinext.local/app/models'
import type { Snapshot } from '../bindings/downkyinext.local/app/queue/models'
import ActionMenu from './components/ActionMenu.vue'
import { queueIcons } from './components/actionIcons'
import './windows-toolbar.css'
import './fluent/windows-winui3.css'
import { useCrossfade } from './useCrossfade'
import { useSlidingIndicator } from './fluent/useSlidingIndicator'
import DownloadInput from './DownloadInput.vue'
import DownloadQueue from './components/DownloadQueue.vue'
import SettingsView from './components/SettingsView.vue'
import ToolboxView from './components/ToolboxView.vue'
import LoginDialog from './components/LoginDialog.vue'
import AccountView from './components/AccountView.vue'
import { useUpdates } from './useUpdates'
import { transferring } from './transfer'
import { messageOf } from './format'

type PrimaryTab = 'download' | 'queue' | 'settings'
type Tab = PrimaryTab | 'tools' | 'account'
const tabs = [
  { id: 'download', label: '下载' },
  { id: 'queue', label: '下载队列' },
  { id: 'settings', label: '设置' },
] as const
const buildInfo = ref<BuildInfo>()
const active = ref<Tab>('download')
const navDir = ref<'from-right' | 'from-left' | 'aux' | ''>('')
const lastPrimary = ref<PrimaryTab>('download')
const platform = ref('')
const workspace = ref<HTMLElement>()
function isAuxTab(tab: Tab) {
  return tab === 'tools' || tab === 'account'
}
const leavingPage = useCrossfade(active,
  key => workspace.value?.querySelector<HTMLElement>(`:scope > .${key}-page`),
  (to, from) => {
    if (platform.value !== 'darwin') return false
    const fromAux = isAuxTab(from)
    const toAux = isAuxTab(to)
    if (!fromAux && toAux) return 'aux-in'
    if (fromAux && !toAux) return 'aux-out'
    return 'fade'
  }, 180)
const windowFocused = ref(typeof document === 'undefined' ? true : document.hasFocus())
const primaryNav = ref<HTMLElement>()
const primaryIndicator = ref<HTMLElement>()
const activeTabIndex = computed(() => tabs.findIndex(tab => tab.id === active.value))
useSlidingIndicator(
  primaryNav,
  primaryIndicator,
  () => activeTabIndex.value,
  () => platform.value === 'windows' && !nativeToolbar.value,
  20,
)
const fonts = ref<string[]>([])
const uiFont = computed(() => {
  const value = snapshot.value?.settings.uiFont ?? ''
  if (platform.value !== 'windows' || !value.startsWith('family:')) return
  const family = value.slice(7)
  if (fonts.value.includes(family)) return '"' + CSS.escape(family) + '", var(--win-system-font)'
})
async function refreshFonts() {
  if (platform.value !== 'windows') return
  try {
    const families = await DesktopService.InstalledFonts()
    const collator = new Intl.Collator('zh-CN', { numeric: true })
    if (families) fonts.value = families.sort(collator.compare)
  } catch { /* Retain the last successful list and allow the system fallback. */ }
}
provide('platform', platform)
const account = ref<Account>()
const accountError = ref('')
const checkingAccount = ref(false)
const showLogin = ref(false)
const warningOpen = ref(false)
const modalOpen = computed(() => showLogin.value || warningOpen.value)
const accountLabel = computed(() => account.value?.loggedIn ? 'B 站账号' : '登录 B 站账号')
const snapshot = ref<Snapshot>()
const updates = useUpdates(() => !!snapshot.value?.settings.autoUpdateCheck)
const toolQueueActive = ref(false)
type SettingsDestination = '软件更新' | '视频'
const settingsRequest = ref<{ section: SettingsDestination, seq: number }>()
let settingsRequestSeq = 0
const error = ref('')
const linkFromAccount = ref('')
const menuOpen = ref(false)
const moreButton = ref<HTMLButtonElement>()
const toolbarItems = [
  { title: 'B 站账号', icon: 'account', run: () => navigate('account') },
  { title: '工具箱', icon: 'toolbox', run: () => navigate('tools') },
  { title: '退出 DownKyi Next', icon: 'quit', divider: true, run: () => DesktopService.WindowAction('quit') },
]
function chooseToolbarItem(index: number) {
  menuOpen.value = false
  toolbarItems[index]?.run()
}
const quitHint = ref(false)
const holdDuration = 1200
const quitDetail = ref('')
const transfers = computed(() => snapshot.value?.jobs?.filter(transferring).length ?? 0)
const toolbarTransfers = computed(() => platform.value === 'darwin' ? transfers.value : 0)
const downloadActive = computed(() => snapshot.value?.jobs?.some(job => ['waiting', 'running', 'stopping'].includes(job.status)))
let holdQuit: ReturnType<typeof setTimeout> | undefined
const theme = computed(() => snapshot.value?.settings.theme ?? 'system')
let unsubscribe: Array<() => void> = []
let accountRequest = 0

const nativeToolbar = ref(false)
const mica = ref(false)
async function refreshMaterial() {
  if (platform.value === 'windows') {
    mica.value = await DesktopService.MicaEnabled().catch(() => false)
  }
}
watch(() => account.value?.loggedIn, loggedIn => { if (loggedIn) showLogin.value = false })
watch([platform, active, () => account.value?.loggedIn, modalOpen, theme, toolbarTransfers], async () => {
  if (platform.value !== 'darwin' && platform.value !== 'windows') return
  const index = tabs.findIndex(tab => tab.id === active.value)
  try {
    nativeToolbar.value = await DesktopService.SyncToolbar(index, !!account.value?.loggedIn, modalOpen.value, theme.value, toolbarTransfers.value)
  } catch { nativeToolbar.value = false }
})

const snapshotError = ref('')
const dismissedSnapshotError = ref('')
watch(() => snapshot.value?.error, value => {
  if (!value) dismissedSnapshotError.value = ''
})
const bannerMessage = computed(() => {
  const snapErr = snapshot.value?.error
  return (snapErr && snapErr !== dismissedSnapshotError.value ? snapErr : '') || snapshotError.value || error.value
})
function dismissBanner() {
  if (snapshot.value?.error) dismissedSnapshotError.value = snapshot.value.error
  snapshotError.value = ''
  error.value = ''
}
let readingSnapshot = false
let refreshPending = false

// Several workers can notify us while one full queue snapshot is in flight.
async function refresh() {
  if (readingSnapshot) {
    refreshPending = true
    return
  }
  readingSnapshot = true
  try {
    do {
      refreshPending = false
      try {
        const next = await DesktopService.Snapshot()
        if (!snapshot.value || next.revision >= snapshot.value.revision) snapshot.value = next
        snapshotError.value = ''
      } catch (err) {
        snapshotError.value = messageOf(err)
      }
    } while (refreshPending)
  } finally {
    readingSnapshot = false
  }
}

function navigate(tab: Tab) {
  if (warningOpen.value) return
  const prev = active.value
  if (tab !== prev) {
    const fromIdx = tabs.findIndex(item => item.id === prev)
    const toIdx = tabs.findIndex(item => item.id === tab)
    navDir.value = fromIdx >= 0 && toIdx >= 0
      ? (toIdx > fromIdx ? 'from-right' : 'from-left')
      : 'aux'
  }
  if (tab !== 'tools' && tab !== 'account') lastPrimary.value = tab
  active.value = tab
  menuOpen.value = false
  if (tab !== 'account') showLogin.value = false
  else if (!checkingAccount.value) void refreshAccount()
}

async function refreshAccount() {
  const request = ++accountRequest
  checkingAccount.value = true
  accountError.value = ''
  try {
    const next = await DesktopService.Account()
    if (request === accountRequest) account.value = next
  } catch (err) {
    if (request === accountRequest) accountError.value = messageOf(err)
  } finally {
    if (request === accountRequest) checkingAccount.value = false
  }
}

function openAccount() {
  if (account.value?.loggedIn) navigate('account')
  else showLogin.value = true
}

function openSource(source: string) {
  linkFromAccount.value = source
  navigate('download')
}

function openSettingsSection(section: SettingsDestination) {
  settingsRequest.value = { section, seq: ++settingsRequestSeq }
  navigate('settings')
}

let toolRequest = 0
async function refreshToolQueueState() {
  const request = ++toolRequest
  try {
    const state = await DesktopService.ToolQueueSnapshot()
    if (request === toolRequest) toolQueueActive.value = Boolean(state?.active)
  } catch { /* Keep the last known toolbox queue state. */ }
}

async function openMore(event: MouseEvent) {
  if (platform.value !== 'darwin') {
    menuOpen.value = !menuOpen.value
    return
  }
  const bounds = (event.currentTarget as HTMLButtonElement).getBoundingClientRect()
  menuOpen.value = true
  try {
    await DesktopService.OpenToolbarMenu(Math.max(0, Math.round(bounds.right - 176)), Math.round(bounds.bottom + 4))
  } catch (err) {
    error.value = messageOf(err)
  } finally {
    menuOpen.value = false
  }
}

function releaseFocus(event: KeyboardEvent) {
  if (event.isComposing || event.keyCode === 229 || event.defaultPrevented) return
  const control = event.target
  if (!(control instanceof HTMLElement)) return
  // WebKit can consume keydown while its native picker is open.
  if (!(control instanceof HTMLSelectElement) &&
      (event.type === 'keyup' || !control.matches('input, textarea, .select-trigger, .settings-page button, fluent-text-input, fluent-switch'))) return
  event.preventDefault()
  if (control.shadowRoot?.activeElement instanceof HTMLElement) {
    control.shadowRoot.activeElement.blur()
  }
  control.blur()
}

function shortcuts(event: KeyboardEvent) {
  if (!(platform.value === 'darwin' ? event.metaKey : event.ctrlKey)) return
  const key = event.key.toLowerCase()
  if (key === '1' || key === '2' || key === '3' || key === ',') {
    event.preventDefault()
    if (modalOpen.value) return
    navigate(key === '1' ? 'download' : key === '2' ? 'queue' : 'settings')
  }
  if (platform.value !== 'darwin') return
  if (key === 'w') { event.preventDefault(); void DesktopService.WindowAction('close') }
  if (key !== 'q') return
  event.preventDefault()
  if (event.repeat || holdQuit !== undefined) return
  if (!toolQueueActive.value && !downloadActive.value) {
    void DesktopService.WindowAction('quit')
    return
  }
  quitDetail.value = toolQueueActive.value
    ? (downloadActive.value ? '下载将暂停并保存，媒体任务将取消' : '当前及等待中的媒体任务将取消')
    : '下载将暂停并保存进度'
  quitHint.value = true
  holdQuit = setTimeout(() => {
    holdQuit = undefined
    quitHint.value = false
    void DesktopService.WindowAction('confirm-quit')
  }, holdDuration)
}

function releaseQuit(event?: KeyboardEvent) {
  if (event && !['q', 'meta'].includes(event.key.toLowerCase())) return
  clearTimeout(holdQuit)
  holdQuit = undefined
  quitHint.value = false
}

onMounted(async () => {
  window.addEventListener('keydown', shortcuts)
  window.addEventListener('keyup', releaseQuit)
  window.addEventListener('blur', lostFocus)
  window.addEventListener('focus', checkAccountOnFocus)
  unsubscribe = [
    Events.On('downloads:changed', () => { void refresh() }),
    Events.On('account:changed', () => { void refreshAccount() }),
    Events.On('toolbox:changed', () => { void refreshToolQueueState() }),
    Events.On('navigation:open', ({ data }) => {
      if (modalOpen.value) return
      if (data === 'login') openAccount()
      else if (data === 'account' || data === 'tools' || data === 'download' || data === 'queue' || data === 'settings') navigate(data)
    }),
  ]
  void refreshAccount()
  void refreshToolQueueState()
  void DesktopService.BuildInfo().then(value => { buildInfo.value = value }).catch(err => { error.value = messageOf(err) })
  await refresh()
  platform.value = await DesktopService.Platform()
  void refreshFonts()
  void refreshMaterial()
})
function lostFocus() {
  windowFocused.value = false
  releaseQuit()
}
function checkAccountOnFocus() {
  windowFocused.value = true
  void refreshFonts()
  void refreshMaterial()
  if (!checkingAccount.value) void refreshAccount()
  if (snapshotError.value) void refresh()
}
onUnmounted(() => {
  accountRequest++
  unsubscribe.forEach(stop => stop())
  window.removeEventListener('keydown', shortcuts)
  window.removeEventListener('keyup', releaseQuit)
  window.removeEventListener('blur', lostFocus)
  window.removeEventListener('focus', checkAccountOnFocus)
  clearTimeout(holdQuit)
})
</script>

<template>
  <div class="app-shell" :data-theme="theme" :data-platform="platform" :data-mica="mica || undefined"
    :data-inactive="!windowFocused || undefined"
    :data-ui-font="snapshot?.settings.uiFont" :style="{ '--win-ui-font': uiFont }" @keydown.esc="menuOpen = false">
    <header class="titlebar">
      <template v-if="!nativeToolbar">
      <nav ref="primaryNav" class="primary-tabs" aria-label="主导航">
        <button v-for="tab in tabs" :key="tab.id" type="button" tabindex="-1" :class="{ selected: active === tab.id, 'queue-tab': tab.id === 'queue' }"
          :aria-current="active === tab.id ? 'page' : undefined" @click="navigate(tab.id)">
          {{ tab.label }}<span v-if="tab.id === 'queue' && transfers" class="queue-count"
            :aria-label="`下载中 ${transfers} 项`" :title="`下载中 ${transfers} 项`">{{ transfers }}</span>
        </button>
        <span v-if="platform === 'windows'" ref="primaryIndicator" class="nav-indicator" aria-hidden="true" />
      </nav>
      <div class="toolbar-actions">
        <button type="button" tabindex="-1" class="toolbar-button" :class="{ 'login-button': !account?.loggedIn }" :title="accountLabel" :aria-label="accountLabel" @click="openAccount">
          <svg v-if="account?.loggedIn" class="toolbar-svg" width="18" height="18" viewBox="0 0 24 24" aria-hidden="true">
            <circle cx="12" cy="12" r="9.2" />
            <circle cx="12" cy="9.2" r="2.8" />
            <path d="M6.8 18.6a6.4 6.4 0 0 1 10.4 0" />
          </svg>
          <svg v-else class="toolbar-svg" width="17" height="17" viewBox="0 0 24 24" aria-hidden="true">
            <rect x="3.5" y="3.5" width="6.5" height="6.5" rx="1.2" />
            <rect x="14" y="3.5" width="6.5" height="6.5" rx="1.2" />
            <rect x="3.5" y="14" width="6.5" height="6.5" rx="1.2" />
            <path d="M6.75 6.75h.01M17.25 6.75h.01M6.75 17.25h.01M14 14h2.5v2.5H14zM19.5 14v2.5M14 19.5h2.5M18 18h2.5v2.5H18z" />
          </svg>
        </button>
        <button ref="moreButton" type="button" tabindex="-1" class="toolbar-button more-button" title="更多" aria-label="更多" aria-haspopup="true" :aria-expanded="menuOpen" @click="openMore">
          <svg v-if="platform === 'windows'" class="toolbar-svg" width="18" height="18" viewBox="0 0 24 24" aria-hidden="true">
            <path :d="queueIcons.more" stroke-width="3.5" />
          </svg>
          <svg v-else class="toolbar-svg" width="18" height="18" viewBox="0 0 24 24" aria-hidden="true">
            <circle cx="12" cy="12" r="9.2" />
            <circle class="dot" cx="8.2" cy="12" r="1.15" />
            <circle class="dot" cx="12" cy="12" r="1.15" />
            <circle class="dot" cx="15.8" cy="12" r="1.15" />
          </svg>
        </button>
        <ActionMenu v-if="menuOpen && moreButton && platform === 'windows'" :anchor="moreButton" :items="toolbarItems"
          @choose="chooseToolbarItem" @close="menuOpen = false" />
      </div>
      </template>
    </header>
    <div v-if="buildInfo?.channel === 'DEV'" class="development-ribbon" aria-hidden="true"><span>{{ buildInfo.channel }}</span></div>
    <div v-if="bannerMessage" role="alert" class="banner">
      <span class="banner-text">{{ bannerMessage }}</span>
      <button type="button" class="banner-close" aria-label="关闭提示" title="关闭" @click="dismissBanner">
        <svg width="12" height="12" viewBox="0 0 12 12" aria-hidden="true"><path d="M2.5 2.5 9.5 9.5M9.5 2.5l-7 7" /></svg>
      </button>
    </div>
    <div v-else-if="updates.notice && !modalOpen" role="status" class="banner update-notice">
      <span class="banner-text">发现新版本 {{ updates.tag }}</span>
      <button class="text-link" @click="updates.dismiss(); openSettingsSection('软件更新')">查看更新</button>
      <button class="banner-close" aria-label="关闭更新提示" @click="updates.dismiss">×</button>
    </div>
    <main v-if="snapshot" ref="workspace" class="workspace" :data-nav-dir="navDir || undefined" @click="menuOpen = false"
      @keydown.esc="releaseFocus" @keyup.esc="releaseFocus">
      <DownloadInput v-show="active === 'download' || leavingPage === 'download'" :inert="leavingPage === 'download'" :settings="snapshot.settings" :has-jobs="!!snapshot.jobs?.length"
        :platform="platform" :active="active === 'download'" @modal="warningOpen = $event"
        :incoming-link="linkFromAccount" @consumed="linkFromAccount = ''" @show-queue="navigate('queue')" />
      <DownloadQueue v-show="active === 'queue' || leavingPage === 'queue'" :inert="leavingPage === 'queue'" :active="active === 'queue'" :jobs="snapshot.jobs ?? []" :transfers="transfers" :platform="platform" @modal="warningOpen = $event" />
      <SettingsView @modal="warningOpen = $event" v-show="active === 'settings' || leavingPage === 'settings'" :inert="leavingPage === 'settings'" :active="active === 'settings'"
        :settings="snapshot.settings" :platform="platform" :fonts="fonts" :build-info="buildInfo" :updates="updates" :requested-section="settingsRequest" />
      <ToolboxView v-if="active === 'tools' || leavingPage === 'tools'" :inert="leavingPage === 'tools'" :ffmpeg-path="snapshot.settings.ffmpegPath"
        @back="navigate(lastPrimary)" @open-settings="openSettingsSection('视频')" />
      <AccountView v-if="active === 'account' || leavingPage === 'account'" :inert="leavingPage === 'account'" :account="account" :account-error="accountError"
        :checking-account="checkingAccount" @login="openAccount" @retry="refreshAccount"
        @back="navigate(lastPrimary)" @open="openSource" />
    </main>
    <LoginDialog v-if="showLogin" @close="showLogin = false" />
    <Transition name="quit-hint">
      <div v-if="quitHint" class="quit-hint" role="status" :style="{ '--hold-time': holdDuration + 'ms' }">
        <div class="quit-command">按住 <kbd>⌘</kbd><kbd>Q</kbd> 退出</div>
        <span>{{ quitDetail }}</span>
        <div class="quit-progress" aria-hidden="true"></div>
        <small>松开即可取消</small>
      </div>
    </Transition>
  </div>
</template>
