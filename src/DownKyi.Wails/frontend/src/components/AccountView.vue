<script setup lang="ts">
import { computed, inject, onUnmounted, ref, watch, type Ref } from 'vue'
import { DesktopService } from '../../bindings/downkyinext.local/app'
import type { Account, Folder, LibraryCursor, LibraryEntry } from '../../bindings/downkyinext.local/app/download/models'
import { messageOf } from '../format'
import { useSlidingIndicator } from '../fluent/useSlidingIndicator'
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
  <section class="auxiliary-page account-page" tabindex="-1" aria-label="B 站账号">
    <div class="auxiliary-header">
      <button type="button" class="back-button" @click="emit('back')">
        <svg v-if="platform === 'windows'" width="14" height="14" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
          <path d="M11 4.5 5.5 10 11 15.5M6 10h9.5" />
        </svg>
        <span v-else aria-hidden="true">‹ </span>返回
      </button>
      <h1>B 站账号</h1>
    </div>
    <p v-if="error || accountError" class="error" role="alert">{{ error || accountError }}</p>
    <template v-if="!account?.loggedIn">
      <div class="empty login-panel">
        <button v-if="accountError && !account" @click="emit('retry')">重新读取账号</button>
        <button v-else class="primary" :disabled="checkingAccount" @click="emit('login')">扫码登录</button>
      </div>
    </template>
    <template v-else>
      <div class="setting-row settings-group account-profile">
        <span class="value"><strong>{{ account.name }}</strong><span class="muted"> · UID {{ account.uid }}</span></span>
        <button @click="logout">退出 B 站登录</button>
      </div>
      <nav ref="accountNav" class="segmented account-tabs" aria-label="账号列表">
        <button v-for="[id, label] in tabs" :key="id" type="button" :class="{ selected: section === id }" :aria-current="section === id ? 'true' : undefined" @click="select(id)">{{ label }}</button>
        <span v-if="platform === 'windows'" ref="accountIndicator" class="nav-indicator" aria-hidden="true" />
      </nav>
      <div :key="section" class="account-content" :data-slide="sectionDir || undefined">
        <div v-if="section === 'favorites' && folders.length" class="setting-row"><span class="select-field"><span>收藏夹</span><SelectMenu v-model="folder" :options="folderOptions" aria-label="收藏夹" @change="load()" /></span></div>
        <form v-if="section === 'uploads'" class="input-row" @submit.prevent="uid > 0 && !loading && load()"><label for="uid">UP 主 UID</label><input id="uid" v-model.number="uid" type="number" min="1" :disabled="loading" /><button type="submit" :disabled="loading || !(uid > 0)">{{ loading ? '读取中…' : '查看投稿' }}</button></form>
        <div v-if="entries.length" class="settings-group account-links">
          <div v-for="(entry, index) in entries" :key="`${entry.input}-${index}`" class="setting-row"><button @click="emit('open', entry.input)">{{ entry.title || entry.input }}</button></div>
        </div>
        <p v-else class="muted">{{ loading ? '正在读取…' : '没有可显示的视频。' }}</p>
        <button v-if="next" :disabled="loading" @click="load(next)">{{ loading ? '加载中…' : '加载更多' }}</button>
      </div>
    </template>
  </section>
</template>
