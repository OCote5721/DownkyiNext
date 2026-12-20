<script setup lang="ts">
import { computed, inject, onUnmounted, ref, watch, type Ref } from 'vue'
import { DesktopService } from '../../bindings/downkyinext.local/app'
import type { Account, Folder, LibraryCursor, LibraryEntry } from '../../bindings/downkyinext.local/app/download/models'
import { messageOf } from '../format'
import { useSlidingIndicator } from '../fluent/useSlidingIndicator'
import AuxiliaryHeader from './AuxiliaryHeader.vue'
import SelectMenu from './SelectMenu.vue'

const platform = inject<Ref<string>>('platform')
const props = defineProps<{ account?: Account, accountError: string, checkingAccount: boolean }>()
const emit = defineEmits<{ back: [], open: [source: string], retry: [], login: [] }>()
const tabs = [['favorites', '收藏夹'], ['anime', '追番'], ['series', '追剧'], ['later', '稍后再看'], ['history', '观看历史'], ['uploads', 'UP 主投稿']] as const
const accountNav = ref<HTMLElement>()
const accountIndicator = ref<HTMLElement>()
const error = ref('')
const section = ref('favorites')
const sectionDir = ref<'from-right' | 'from-left' | ''>('')
const sectionIndex = computed(() => tabs.findIndex(([id]) => id === section.value))
useSlidingIndicator(
  accountNav,
  accountIndicator,
  () => sectionIndex.value,
  () => platform?.value === 'windows' && Boolean(props.account?.loggedIn),
  12,
)
const folders = ref<Folder[]>([])
const folder = ref(0)
const folderOptions = computed(() => folders.value.map(item => ({ value: item.id, label: item.title })))
const uid = ref(0)
const entries = ref<LibraryEntry[]>([])
const next = ref<LibraryCursor | null>(null)
const loading = ref(false)
let loadID = 0

async function select(value: string) {
  const request = ++loadID
  if (value !== section.value) {
    const fromIdx = tabs.findIndex(([id]) => id === section.value)
    const toIdx = tabs.findIndex(([id]) => id === value)
    if (fromIdx >= 0 && toIdx >= 0) {
      sectionDir.value = toIdx > fromIdx ? 'from-right' : 'from-left'
    }
  }
  section.value = value
  loading.value = false
  error.value = ''
  entries.value = []
  next.value = null
  if (value === 'favorites' && !folders.value.length) {
    try {
      const result = await DesktopService.Folders()
      if (request !== loadID) return
      folders.value = result ?? []
      folder.value = folders.value[0]?.id ?? 0
    } catch (err) {
      if (request === loadID) error.value = messageOf(err)
      return
    }
  }
  if (section.value === value) await load()
}

async function load(cursor: LibraryCursor | null = null) {
  const id = ++loadID
  loading.value = true
  error.value = ''
  if (!cursor) { entries.value = []; next.value = null }
  try {
    if (section.value === 'favorites' && !folder.value) return
    const response = await DesktopService.Library(section.value, section.value === 'uploads' ? uid.value : folder.value,
      cursor ?? { page: 1, max: 0, view_at: 0, business: '' })
    if (id !== loadID) return
    entries.value = [...entries.value, ...(response.entries ?? [])]
    next.value = response.next
  } catch (err) { if (id === loadID) error.value = messageOf(err) }
  finally { if (id === loadID) loading.value = false }
}

async function logout() {
  try { await DesktopService.Logout() }
  catch (err) { error.value = messageOf(err) }
}

watch(() => props.account?.uid, (uidValue, previous) => {
  if (uidValue === previous) return
  loadID++
  error.value = ''
  loading.value = false
  folder.value = 0
  next.value = null
  uid.value = 0
  entries.value = []
  folders.value = []
  if (props.account?.loggedIn && uidValue) {
    uid.value = uidValue
    void select('favorites')
  }
}, { immediate: true })

onUnmounted(() => { loadID++ })
</script>

<template>
  <section class="auxiliary-page account-page" :class="{ 'signed-out': !account?.loggedIn }" tabindex="-1" aria-label="B 站账号">
    <AuxiliaryHeader title="B 站账号" @back="emit('back')" />
    <div v-if="!account?.loggedIn" class="login-panel">
      <div class="profile-symbol" aria-hidden="true">
        <svg viewBox="0 0 48 48" width="48" height="48" fill="currentColor">
          <circle cx="24" cy="16" r="8.2" />
          <path d="M8 38c0-7 7-11 16-11s16 4 16 11c0 3-32 3-32 0Z" />
        </svg>
      </div>
      <template v-if="checkingAccount">
        <h2 role="status">正在读取账号…</h2>
      </template>
      <template v-else-if="accountError">
        <h2>无法读取账号</h2>
        <p class="error" role="alert">{{ accountError }}</p>
        <button class="primary" @click="emit('retry')">重新读取账号</button>
      </template>
      <template v-else>
        <h2>登录 B 站账号</h2>
        <p class="muted">从收藏夹、追番追剧和观看历史中选择视频。</p>
        <button class="primary" @click="emit('login')">
          <svg width="16" height="16" viewBox="0 0 20 20" fill="none" stroke="currentColor"
            stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
            <path d="M2 7V2h5v5ZM13 7V2h5v5ZM2 18v-5h5v5ZM12 12h2v2h-2ZM18 12v2m0 4h-2m-4 0h.3" />
          </svg>扫码登录
        </button>
      </template>
    </div>
    <template v-else>
      <p v-if="error || accountError" class="error" role="alert">{{ error || accountError }}</p>
      <div class="setting-row settings-group account-profile">
        <div class="account-identity">
          <span class="account-avatar" aria-hidden="true">
            <svg viewBox="0 0 24 24" width="18" height="18" fill="currentColor">
              <circle cx="12" cy="8.2" r="3.8" />
              <path d="M5 19c0-3.3 3.1-5.2 7-5.2s7 1.9 7 5.2c0 1.4-14 1.4-14 0Z" />
            </svg>
          </span>
          <span class="value"><strong :title="account.name">{{ account.name }}</strong><span class="muted"> · UID {{ account.uid }}</span></span>
        </div>
        <button type="button" @click="logout">退出 B 站登录</button>
      </div>
      <nav ref="accountNav" class="segmented account-tabs" aria-label="账号列表">
        <button v-for="[id, label] in tabs" :key="id" type="button" :class="{ selected: section === id }" :aria-current="section === id ? 'true' : undefined" @click="select(id)">{{ label }}</button>
        <span v-if="platform === 'windows'" ref="accountIndicator" class="nav-indicator" aria-hidden="true" />
      </nav>
      <div :key="section" class="account-content" :data-slide="sectionDir || undefined">
        <div v-if="section === 'favorites' && folders.length" class="account-toolbar"><span class="select-field"><span>收藏夹</span><SelectMenu v-model="folder" :options="folderOptions" aria-label="收藏夹" @change="load()" /></span></div>
        <form v-if="section === 'uploads'" class="input-row uploads-form" @submit.prevent="uid > 0 && !loading && load()"><label for="uid">UP 主 UID</label><input id="uid" v-model.number="uid" type="number" min="1" :disabled="loading" /><button type="submit" :disabled="loading || !(uid > 0)">{{ loading ? '读取中…' : '查看投稿' }}</button></form>
        <div v-if="entries.length" class="settings-group account-links">
          <div v-for="(entry, index) in entries" :key="`${entry.input}-${index}`" class="setting-row">
            <button type="button" :title="entry.title || entry.input" @click="emit('open', entry.input)">
              <span class="entry-title">{{ entry.title || entry.input }}</span>
              <svg class="entry-chevron" width="12" height="12" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
                <path d="M6 3.5 10.5 8 6 12.5" />
              </svg>
            </button>
          </div>
        </div>
        <p v-else class="muted account-empty">{{ loading ? '正在读取…' : '没有可显示的视频。' }}</p>
        <button v-if="next" type="button" class="load-more" :disabled="loading" @click="load(next)">{{ loading ? '加载中…' : '加载更多' }}</button>
      </div>
    </template>
  </section>
</template>

<style scoped>
.account-page {
  display: flex;
  flex-direction: column;
  height: 100%;
  min-height: 0;
  overflow: hidden;
  gap: 10px;
  padding: 0 2px 4px;
}
.account-page > * { flex: none; min-width: 0; }
.login-panel {
  flex: 1;
  min-height: 0;
  overflow: auto;
  display: grid;
  place-content: center;
  justify-items: center;
  padding: 14px 12px 40px;
  text-align: center;
  gap: 8px;
}
.profile-symbol {
  display: grid;
  place-items: center;
  width: 74px;
  height: 74px;
  border-radius: 50%;
  background: color-mix(in srgb, var(--accent) 12%, transparent);
  color: var(--link);
  margin-bottom: 7px;
}
.account-page .login-panel h2 { margin: 0; font-size: 19px; line-height: 1.35; font-weight: 600; }
.login-panel p { margin: 0; max-width: 27em; line-height: 1.6; text-wrap: balance; overflow-wrap: anywhere; }
.login-panel button { margin-top: 10px; display: inline-flex; align-items: center; gap: 7px; min-height: 32px; padding-inline: 18px; font-size: 13px; }
.account-profile { min-width: 0; }
.account-identity { display: flex; align-items: center; gap: 10px; min-width: 0; flex: 1; }
.account-avatar {
  flex: none;
  display: grid;
  place-items: center;
  width: 30px;
  height: 30px;
  border-radius: 50%;
  background: color-mix(in srgb, var(--accent) 13%, transparent);
  color: var(--link);
}
.account-profile .value { display: flex; align-items: baseline; gap: 4px; text-align: left; min-width: 0; flex: 1; }
.account-profile strong { min-width: 0; overflow: hidden; text-overflow: ellipsis; }
.account-profile .muted { flex: none; }
.account-profile button { flex: none; white-space: nowrap; }
.account-tabs {
  display: flex;
  align-items: center;
  align-self: flex-start;
  min-height: 32px;
  max-width: 100%;
  overflow-x: auto;
  overflow-y: hidden;
}
.account-tabs::-webkit-scrollbar { display: none; }
.account-tabs button {
  flex: none;
  min-height: 26px;
  padding: 2px 11px;
}
.account-content {
  flex: 1;
  min-height: 0;
  overflow-x: hidden;
  overflow-y: auto;
  display: flex;
  flex-direction: column;
  gap: 10px;
  padding-bottom: 8px;
  scrollbar-width: thin;
}
.account-content > * { flex: none; min-width: 0; }
.account-toolbar { display: flex; align-items: center; }
.account-toolbar .select-field { min-width: 0; max-width: 100%; }
.account-toolbar .select-field > span { flex: none; white-space: nowrap; }
.account-toolbar :deep(select),
.account-toolbar :deep(.select-trigger) { min-width: 120px; max-width: min(360px, 68vw); }
.uploads-form { min-width: 0; }
.uploads-form label, .uploads-form button { flex: none; white-space: nowrap; }
.account-links { overflow: hidden; }
.account-links .setting-row { padding: 0; min-height: 0; }
.account-links button {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  width: 100%;
  min-width: 0;
  min-height: 38px;
  padding: 8px 12px;
  border: 0;
  border-radius: 0;
  background: transparent;
  text-align: left;
  font-size: inherit;
}
.account-links .entry-title {
  min-width: 0;
  flex: 1;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.account-links .entry-chevron {
  flex: none;
  color: var(--muted);
  opacity: .55;
}
@media (prefers-reduced-motion: no-preference) {
  .account-links .entry-chevron { transition: opacity 110ms ease; }
}
.account-links button:hover:not(:disabled) .entry-chevron { opacity: .95; }
.account-links button:hover:not(:disabled) { background: var(--hover); }
.account-empty { margin: 4px 2px; }
.load-more { align-self: center; min-width: 96px; }
[data-platform='darwin'] .account-profile,
[data-platform='darwin'] .account-links { box-shadow: inset 0 0 0 1px var(--divider); }
[data-platform='darwin'] .account-profile { min-height: 44px; padding: 8px 12px; }
[data-platform='darwin'] .account-profile button,
[data-platform='darwin'] .account-toolbar :deep(select),
[data-platform='darwin'] .uploads-form button,
[data-platform='darwin'] .load-more {
  min-height: 27px;
  background-color: var(--select-fill);
  border-color: var(--select-border);
  box-shadow: 0 1px 2px var(--task-shadow);
}
[data-platform='darwin'] .account-profile button:enabled:hover,
[data-platform='darwin'] .account-toolbar :deep(select):enabled:hover,
[data-platform='darwin'] .uploads-form button:enabled:hover,
[data-platform='darwin'] .load-more:enabled:hover { background-color: var(--select-hover); }
[data-platform='windows'] .login-panel button {
  font-size: var(--win-body-size);
  line-height: var(--win-body-line);
}
[data-platform='windows'] .account-avatar {
  width: 32px;
  height: 32px;
}
[data-platform='windows'] .segmented.account-tabs { flex: none; min-height: 31px; overflow-y: hidden; }
[data-platform='windows'] .account-links button {
  min-height: 44px;
  padding: 8px 16px;
  border: 0;
  border-radius: 0;
  background: transparent;
  box-shadow: none;
}
[data-platform='windows'] .account-links button:hover:not(:disabled) {
  background: color-mix(in srgb, var(--text) 5%, transparent);
}
[data-platform='windows'] .account-links button:active:not(:disabled) {
  background: color-mix(in srgb, var(--text) 9%, transparent);
  filter: none;
}
</style>
