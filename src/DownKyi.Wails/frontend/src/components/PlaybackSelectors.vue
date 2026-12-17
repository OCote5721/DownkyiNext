<script setup lang="ts">
import { computed } from 'vue'
import type { Choice, PlaybackOptions } from '../../bindings/downkyinext.local/app/download/models'
import { audioLabel, codecLabel, qualityLabel } from '../format'
import SelectMenu from './SelectMenu.vue'

type Track = 'quality' | 'audio' | 'codec'
const props = defineProps<{ page: number, options: PlaybackOptions, modelValue: Choice, disabled: boolean }>()
const emit = defineEmits<{ 'update:modelValue': [choice: Choice] }>()
const choices = computed(() => props.options.choices ?? [])
const currentQuality = computed(() => choices.value.filter(choice => choice.quality === props.modelValue.quality))
const qualityOptions = computed(() =>
  [...new Set(choices.value.map(choice => choice.quality))].sort((a, b) => b - a)
    .map(value => ({ value, label: qualityLabel(value) })),
)
const audioOptions = computed(() =>
  [...new Set(currentQuality.value.map(choice => choice.audio))]
    .map(value => ({ value, label: audioLabel(value) || '无独立音轨' })),
)
const codecOptions = computed(() =>
  [...new Set(currentQuality.value.map(choice => choice.codec))]
    .map(value => ({ value, label: codecLabel(value) || '源编码' })),
)

function update(track: Track, value: number) {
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
    <span class="select-field"><span>画质</span>
      <SelectMenu :model-value="modelValue.quality" :options="qualityOptions" :aria-label="`第 ${page} 集画质`" :disabled="disabled" @change="update('quality', $event)" />
    </span>
    <span v-if="audioOptions.some(audio => audio.value > 0)" class="select-field"><span>音质</span>
      <SelectMenu :model-value="modelValue.audio" :options="audioOptions" :aria-label="`第 ${page} 集音质`" :disabled="disabled" @change="update('audio', $event)" />
    </span>
    <span v-else class="muted">无独立音轨</span>
    <span class="select-field"><span>编码</span>
      <SelectMenu :model-value="modelValue.codec" :options="codecOptions" :aria-label="`第 ${page} 集编码`" :disabled="disabled" @change="update('codec', $event)" />
    </span>
  </div>
</template>
