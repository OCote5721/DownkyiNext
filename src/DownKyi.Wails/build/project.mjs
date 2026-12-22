import { readFileSync } from 'node:fs'

export const config = 'build/version.json'
export const project = JSON.parse(readFileSync(new URL('../' + config, import.meta.url)))
const { version, build, channel } = project
if (!/^\d+\.\d+\.\d+$/.test(version) || !Number.isInteger(build) || build < 1 || build > 65535 ||
    !['DEV', 'BETA', 'RELEASE'].includes(channel)) {
  throw new Error('Invalid build/version.json')
}
