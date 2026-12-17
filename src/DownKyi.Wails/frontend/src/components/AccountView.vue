<script setup lang="ts">
import { computed, onUnmounted, ref, watch } from 'vue'
import { DesktopService } from '../../bindings/downkyinext.local/app'
import type { Account, Folder, LibraryCursor, LibraryEntry } from '../../bindings/downkyinext.local/app/download/models'
import { messageOf } from '../format'
import SelectMenu from './SelectMenu.vue'

const props = defineProps<{ account?: Account, accountError: string, checkingAccount: boolean }>()
const emit = defineEmits<{ back: [], open: [source: string], retry: [], login: [] }>()
const tabs = [['favorites', '收藏夹'], ['anime', '追番'], ['series', '追剧'], ['later', '稍后再看'], ['history', '观看历史'], ['uploads', 'UP 主投稿']]
const error = ref('')
const section = ref('favorites')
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
  <section class="auxiliary-page" tabindex="-1" aria-label="B 站账号">
    <div class="auxiliary-header"><button @click="emit('back')">‹ 返回</button><h1>B 站账号</h1></div>
    <p v-if="error || accountError" class="error" role="alert">{{ error || accountError }}</p>
    <template v-if="!account?.loggedIn">
      <div class="empty login-panel">
        <button v-if="accountError && !account" @click="emit('retry')">重新读取账号</button>
        <button v-else class="primary" :disabled="checkingAccount" @click="emit('login')">扫码登录</button>
      </div>
    </template>
    <template v-else>
      <div class="setting-row settings-group"><span class="value">{{ account.name }} · UID {{ account.uid }}</span><button @click="logout">退出 B 站登录</button></div>
      <nav class="segmented" aria-label="账号列表"><button v-for="[id, label] in tabs" :key="id" :class="{ selected: section === id }" @click="select(id)">{{ label }}</button></nav>
      <div v-if="section === 'favorites' && folders.length" class="setting-row"><span class="select-field"><span>收藏夹</span><SelectMenu v-model="folder" :options="folderOptions" aria-label="收藏夹" @change="load()" /></span></div>
      <form v-if="section === 'uploads'" class="input-row" @submit.prevent="load()"><label for="uid">UP 主 UID</label><input id="uid" v-model.number="uid" type="number" min="1" /><button>查看投稿</button></form>
      <div v-if="entries.length" class="settings-group account-links">
        <div v-for="(entry, index) in entries" :key="`${entry.input}-${index}`" class="setting-row"><button @click="emit('open', entry.input)">{{ entry.title || entry.input }}</button></div>
      </div>
      <p v-else class="muted">{{ loading ? '正在读取…' : '没有可显示的视频。' }}</p>
      <button v-if="next" :disabled="loading" @click="load(next)">加载更多</button>
    </template>
  </section>
</template>
