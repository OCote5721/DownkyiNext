import { readFileSync, writeFileSync } from 'node:fs'

const [platform, source, output] = process.argv.slice(2)
const { version, build, channel } = JSON.parse(readFileSync(new URL('./version.json', import.meta.url), 'utf8'))
if (!/^\d+\.\d+\.\d+$/.test(version) || !Number.isInteger(build) || build < 1 || build > 65535 ||
    !['DEV', 'BETA', 'RELEASE'].includes(channel)) {
  throw new Error('Invalid build/version.json')
}

const target = platform === 'name' ? source : platform
const product = target === 'darwin' ? 'DownKyi Next' : 'DownKyiNext'
const executable = channel === 'DEV' ? 'DownKyiNext-Wails' : product
if (platform === 'name') {
  console.log(executable)
} else if (platform === 'darwin') {
  function replaceField(plist, key, value) {
    const field = new RegExp(`(<key>${key}</key>\\s*<string>)[^<]*(</string>)`)
    if (!field.test(plist)) throw new Error(`Missing ${key} in ${source}`)
    return plist.replace(field, (_, start, end) => start + value + end)
  }

  const template = replaceField(readFileSync(source, 'utf8'), 'CFBundleExecutable', executable)
  const plist = replaceField(template, 'CFBundleShortVersionString', version)
  writeFileSync(output, replaceField(plist, 'CFBundleVersion', build))
} else if (platform === 'windows') {
  const info = JSON.parse(readFileSync(source, 'utf8'))
  info.fixed.file_version = `${version}.${build}`
  info.fixed.product_version = version
  info.info['0409'].FileVersion = info.fixed.file_version
  info.info['0409'].ProductVersion = version
  writeFileSync(output, JSON.stringify(info, null, 2) + '\n')
} else {
  throw new Error(`Unsupported metadata target: ${platform}`)
}
