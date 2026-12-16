<script setup lang="ts">
import { computed } from 'vue'
import type { Choice, PlaybackOptions } from '../../bindings/downkyinext.local/app/download/models'
import { audioLabel, codecLabel, qualityLabel } from '../format'

type Track = 'quality' | 'audio' | 'codec'
const props = defineProps<{ page: number, options: PlaybackOptions, modelValue: Choice, disabled: boolean }>()
const emit = defineEmits<{ 'update:modelValue': [choice: Choice] }>()
const choices = computed(() => props.options.choices ?? [])
const currentQuality = computed(() => choices.value.filter(choice => choice.quality === props.modelValue.quality))
const qualityOptions = computed(() => [...new Set(choices.value.map(choice => choice.quality))].sort((a, b) => b - a))
const audioOptions = computed(() => [...new Set(currentQuality.value.map(choice => choice.audio))])
const codecOptions = computed(() => [...new Set(currentQuality.value.map(choice => choice.codec))])

function update(track: Track, event: Event) {
  const value = Number((event.target as HTMLSelectElement).value)
  const current = props.modelValue
  const matching = (track === 'quality' ? choices.value : currentQuality.value).filter(choice => choice[track] === value)
  const next = matching.find(choice => (track === 'codec' || choice.codec === current.codec) && (track === 'audio' || choice.audio === current.audio))
    ?? matching.find(choice => track !== 'audio' && choice.audio === current.audio)
    ?? matching.find(choice => track !== 'codec' && choice.codec === current.codec)
    ?? matching[0]
  if (next) emit('update:modelValue', next)
}
</script>

<template>
  <div v-if="options.progressive" class="progressive-quality">
    <span>可用画质</span>
    <span>{{ modelValue.quality ? qualityLabel(modelValue.quality) : '接口未标明' }}</span>
  </div>
  <div v-else class="playback-selectors">
    <label>画质
      <select :value="modelValue.quality" :aria-label="`第 ${page} 集画质`" :disabled="disabled" @change="update('quality', $event)">
        <option v-for="quality in qualityOptions" :key="quality" :value="quality">{{ qualityLabel(quality) }}</option>
      </select>
    </label>
    <label v-if="audioOptions.some(audio => audio > 0)">音质
      <select :value="modelValue.audio" :aria-label="`第 ${page} 集音质`" :disabled="disabled" @change="update('audio', $event)">
        <option v-for="audio in audioOptions" :key="audio" :value="audio">{{ audioLabel(audio) || '无独立音轨' }}</option>
      </select>
    </label>
    <span v-else class="muted">无独立音轨</span>
    <label>编码
      <select :value="modelValue.codec" :aria-label="`第 ${page} 集编码`" :disabled="disabled" @change="update('codec', $event)">
        <option v-for="codec in codecOptions" :key="codec" :value="codec">{{ codecLabel(codec) || '源编码' }}</option>
      </select>
    </label>
  </div>
</template>
