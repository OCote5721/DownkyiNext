<script setup lang="ts">
import { computed, nextTick, onUnmounted, ref, useId, watch } from 'vue'
import { claimFlyout, flyoutPosition, releaseFlyout } from '../flyout'

const props = defineProps<{
  label: string
  defaultLabel: string
  family: string
  fonts: string[]
  active: boolean
  preserveMissing?: boolean
}>()
const emit = defineEmits<{ change: [family: string] }>()
const id = useId()
const field = ref<HTMLDivElement>()
const input = ref<HTMLInputElement>()
const list = ref<HTMLDivElement>()
const open = ref(false)
const query = ref('')
const cursor = ref(-1)
const keyboard = ref(false)
const placement = ref<Record<string, string>>({})
const selected = computed(() => props.preserveMissing || props.fonts.includes(props.family) ? props.family : '')
const displayName = computed(() => selected.value || props.defaultLabel)
const choices = computed(() => {
  const term = query.value.trim().toLowerCase()
  return ['', ...props.fonts].filter(name => (name || props.defaultLabel).toLowerCase().includes(term))
})

function preview(name: string) { return '"' + CSS.escape(name) + '", var(--win-system-font)' }

function reveal() {
  const panel = list.value
  const item = panel?.children[cursor.value] as HTMLElement | undefined
  if (!panel || !item) return
  if (item.offsetTop < panel.scrollTop) panel.scrollTop = item.offsetTop - 4
  else if (item.offsetTop + item.offsetHeight > panel.scrollTop + panel.clientHeight) {
    panel.scrollTop = item.offsetTop + item.offsetHeight - panel.clientHeight + 4
  }
}

function show() {
  if (open.value || !field.value) return
  claimFlyout(close)
  const rect = field.value.getBoundingClientRect()
  const below = window.innerHeight - rect.bottom - 12
  const above = rect.top - 12
  const up = below < 266 && above > below
  const width = Math.min(300, window.innerWidth - 16)
  placement.value = {
    width: width + 'px',
    left: flyoutPosition(rect.right - width, width, window.innerWidth, 8) + 'px',
    maxHeight: Math.min(266, up ? above : below) + 'px',
    [up ? 'bottom' : 'top']: flyoutPosition((up ? window.innerHeight - rect.top : rect.bottom) + 4, 0, window.innerHeight, 8) + 'px',
  }
  query.value = ''
  cursor.value = Math.max(0, choices.value.indexOf(selected.value))
  keyboard.value = false
  open.value = true
  void nextTick(reveal)
  window.addEventListener('resize', close)
  window.addEventListener('blur', close)
  document.addEventListener('scroll', scrolled, true)
  document.addEventListener('pointerdown', outside, true)
}
function scrolled(e: Event) {
  if (e.target !== list.value && e.target !== input.value) close()
}
function outside(e: PointerEvent) {
  if (!field.value?.contains(e.target as Node) && !list.value?.contains(e.target as Node)) close()
}
function close() {
  releaseFlyout(close)
  open.value = false
  window.removeEventListener('resize', close)
  window.removeEventListener('blur', close)
  document.removeEventListener('scroll', scrolled, true)
  document.removeEventListener('pointerdown', outside, true)
}
onUnmounted(close)
watch(() => props.active, active => { if (!active) close() })
function choose(name: string) {
  close()
  emit('change', name)
  input.value?.focus({ preventScroll: true })
  void nextTick(() => input.value?.select())
}
function filter(e: Event) {
  const text = (e.target as HTMLInputElement).value
  show()
  query.value = text
  keyboard.value = true
  const exact = choices.value.findIndex(item => item.toLowerCase() === text.trim().toLowerCase())
  cursor.value = Math.max(0, exact)
  void nextTick(() => {
    if (list.value) list.value.scrollTop = 0
    reveal()
  })
}
function keydown(e: KeyboardEvent) {
  if (e.isComposing || e.keyCode === 229) return
  if (e.key === 'Escape' && open.value) {
    e.preventDefault()
    close()
    void nextTick(() => input.value?.select())
  } else if (e.key === 'Enter' && open.value) {
    e.preventDefault()
    const match = choices.value[cursor.value]
    if (match !== undefined) choose(match)
  } else if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
    e.preventDefault()
    if (!open.value) show()
    else cursor.value = Math.max(0, Math.min(choices.value.length - 1, cursor.value + (e.key === 'ArrowDown' ? 1 : -1)))
    keyboard.value = true
    void nextTick(reveal)
  }
}
</script>

<template>
  <div class="setting-row">
    <label class="setting-label" :for="id">{{ label }}</label>
    <div ref="field" class="font-field">
      <input :id="id" ref="input" role="combobox" aria-autocomplete="list" autocomplete="off" spellcheck="false"
        :aria-expanded="open" :aria-controls="open ? id + '-list' : undefined"
        :aria-activedescendant="open && choices[cursor] !== undefined ? id + '-' + cursor : undefined"
        :value="open ? query : displayName" :placeholder="open ? '搜索字体' : displayName" :title="displayName"
        @focus="input?.select()" @click="show" @input="filter" @keydown="keydown" @blur="close" />
      <button type="button" class="font-arrow" tabindex="-1" :aria-label="'展开或收起' + props.label"
        @mousedown.prevent @click="input?.focus({ preventScroll: true }); open ? close() : show()">
        <svg width="12" height="12" viewBox="0 0 12 12" aria-hidden="true">
          <path d="M1.5 4 6 8.5 10.5 4" fill="none" stroke="currentColor" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round" />
        </svg>
      </button>
    </div>
    <Teleport defer to=".app-shell">
      <div v-if="open" :id="id + '-list'" ref="list" class="select-popup ready font-list" :class="{ keyboard }"
        :style="placement" role="listbox" :aria-label="props.label" @mousedown.prevent
        @pointerleave="!keyboard && (cursor = -1)">
        <div v-for="(name, i) in choices" :id="id + '-' + i" :key="name" role="option"
          class="select-option" :class="{ selected: name === selected, active: cursor === i }"
          :aria-selected="name === selected" :title="name || defaultLabel"
          @pointermove="keyboard = false; cursor = i" @click="choose(name)">
          <span :style="{ fontFamily: name ? preview(name) : 'var(--win-system-font)' }">{{ name || defaultLabel }}</span>
        </div>
        <div v-if="!choices.length" class="font-empty" role="status">没有匹配的字体</div>
      </div>
    </Teleport>
  </div>
</template>

<style scoped>
.font-field {
  display: flex;
  align-items: center;
  width: min(224px, 62%);
  height: 32px;
  border: 1px solid var(--select-border);
  border-bottom-color: var(--select-bottom-border);
  border-radius: 4px;
  background: var(--select-fill);
}
.font-field:hover { background: var(--select-hover); }
.font-field:focus-within { border-bottom-color: var(--accent); box-shadow: inset 0 -1px var(--accent); }
.setting-row .font-field input {
  flex: 1; width: 0; min-width: 0; height: 100%; padding: 0 0 0 11px;
  background: transparent; border: 0; box-shadow: none; outline: none;
  text-align: left; text-overflow: ellipsis; font-size: 14px;
}
.font-arrow { display: grid; place-items: center; width: 32px; height: 100%; padding: 0; color: var(--muted); background: transparent; border: 0; }
.font-arrow:active svg { transform: translateY(2px); }
[data-platform='windows'] .font-list.select-popup.ready { animation: none; }
.font-list .select-option { height: 32px; content-visibility: auto; contain-intrinsic-size: auto 32px; }
.font-list span { white-space: nowrap; text-overflow: ellipsis; overflow: hidden; }
.font-empty { padding: 8px 12px; color: var(--muted); }
@media (forced-colors: active) {
  .font-field:focus-within { outline: 2px solid Highlight; }
}
</style>
