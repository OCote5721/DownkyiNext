export function messageOf(error: unknown): string {
  return error instanceof Error ? error.message : String(error)
}

export function size(bytes: number): string {
  if (bytes <= 0) return '0 B'
  const index = Math.min(Math.floor(Math.log(bytes) / Math.log(1024)), 3)
  return `${(bytes / 1024 ** index).toFixed(index ? 1 : 0)} ${['B', 'KB', 'MB', 'GB'][index]}`
}

export function duration(seconds: number): string {
  if (!seconds) return ''
  const minutes = Math.floor(seconds / 60)
  return `${minutes}:${String(seconds % 60).padStart(2, '0')}`
}

export const qualities = [
  [127, '超高清 8K'], [126, '杜比视界'], [125, 'HDR 真彩'], [120, '4K 超清'],
  [116, '1080P 60帧'], [112, '1080P 高码率'], [80, '1080P 高清'],
  [74, '720P 60帧'], [64, '720P 高清'], [32, '480P 清晰'], [16, '360P 流畅'],
] as const
export const codecs = [[7, 'H.264/AVC'], [12, 'H.265/HEVC'], [13, 'AV1']] as const
export const audioQualities = [
  [30251, 'Hi-Res 无损'], [30250, 'Dolby Atmos'], [30280, '高质量'], [30232, '中质量'], [30216, '低质量'],
] as const

export function qualityLabel(id: number): string {
  return qualities.find(([value]) => value === id)?.[1] ?? String(id)
}
export function codecLabel(id: number): string {
  return codecs.find(([value]) => value === id)?.[1] ?? (id ? String(id) : '')
}
export function audioLabel(id: number): string {
  return audioQualities.find(([value]) => value === id)?.[1] ?? (id ? String(id) : '')
}
