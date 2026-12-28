// Local DEV delivery only. Nothing here publishes a release or deletes an archive.
import { execFileSync } from 'node:child_process'
import { copyFileSync, cpSync, existsSync, lstatSync, mkdirSync, mkdtempSync, readdirSync,
  readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { isDeepStrictEqual, parseArgs } from 'node:util'
import { project } from './project.mjs'
import { digest, revision } from './stamp.mjs'

const root = fileURLToPath(new URL('../../../', import.meta.url))
const bin = join(root, 'tmp/wails-build/bin')
const name = 'DownKyi Next', executable = 'DownKyiNext-Wails', prefix = 'DownKyiNext'
const identifier = 'org.downkyi.next.wails'
const folder = (_, n) => 'wails-build' + n
const { version, channel, build } = project
const { values } = parseArgs({ options: { replace: { type: 'boolean' }, checks: { type: 'string' } } })
const current = join(root, 'release'), archive = join(root, 'archive')
const record = 'BUILD_INFO.md'
const mac = process.platform === 'darwin'
const os = mac ? 'darwin' : 'windows'
const run = (cmd, ...args) => execFileSync(cmd, args, { encoding: 'utf8' }).trim()
const read = path => readFileSync(path, 'utf8')
function check(ok, message) {
  if (!ok) throw Error(message)
}

check(mac || process.platform === 'win32', '请在 macOS 或 Windows 上交付')
check(channel === 'DEV', '此命令只交付 DEV 包')
const receipt = JSON.parse(read(join(bin, os + '-build.json')))
const { arch, builtAt, revision: rev, sha256 } = receipt
check(isDeepStrictEqual(receipt.project, project) && ['amd64', 'arm64'].includes(arch) &&
  rev === revision() && !rev.endsWith('-dirty'), '请先提交源码改动，再运行 wails3 package')
const target = (mac ? 'macos-' : 'windows-') + arch
const app = executable + '.app'
const zip = prefix + '-' + version + '-dev-build' + build + '-' + target + '.zip'
const title = '# ' + name + ' ' + version + ' (DEV) · Build ' + build

function prepare(stage) {
  const output = join(stage, zip)
  if (mac) {
    const bundle = join(stage, app)
    run('ditto', join(bin, app), bundle)
    run('codesign', '--verify', '--strict', bundle)
    const plist = join(bundle, 'Contents/Info.plist')
    const fields = { CFBundleIdentifier: identifier, CFBundleVersion: String(build),
      CFBundleShortVersionString: version, CFBundleExecutable: executable }
    for (const [key, value] of Object.entries(fields)) {
      check(run('plutil', '-extract', key, 'raw', '-o', '-', plist) === value, '不匹配的 ' + key)
    }
    const resources = join(bundle, 'Contents/Resources')
    check(!existsSync(join(resources, 'INSTALL.md')), '应用中仍有旧版安装说明，请重新打包')
    check(read(join(resources, 'LICENSE')) === read(join(root, 'LICENSE')), '应用许可不匹配')
    const binary = join(bundle, 'Contents/MacOS', executable)
    check(run('lipo', '-archs', binary) === (arch === 'amd64' ? 'x86_64' : arch), '架构不符')
    check(digest(readFileSync(binary)) === sha256, '应用与打包记录不符')
    run('ditto', '-c', '-k', '--keepParent', '--norsrc', bundle, output)
    run('unzip', '-tq', output)
  } else {
    copyFileSync(join(bin, executable + '-' + arch + '.zip'), output)
    // Read the standard package without extracting paths into the workspace.
    const entries = run('tar', '-tf', output).split(/\r?\n/).sort()
    check(isDeepStrictEqual(entries, [executable + '.exe', 'LICENSE'].sort()), '非标准 Windows 包')
    const data = execFileSync('tar', ['-xOf', output, executable + '.exe'], { maxBuffer: 256 * 1024 ** 2 })
    check(digest(data) === sha256, 'EXE 与打包记录不符')
    check(execFileSync('tar', ['-xOf', output, 'LICENSE']).equals(readFileSync(join(root, 'LICENSE'))), 'ZIP 许可不匹配')
  }
  const checks = mac ? 'macOS 严格签名、包标识与版本、可执行文件摘要、ZIP 完整性' : 'Windows ZIP 内容与 EXE 摘要'
  return ['## ' + target, '', builtAt + ' · ' + (rev ? 'Git ' + rev + '（源码干净）' : '无可用 Git 版本'),
    '', '[' + zip + '](' + zip + ') · SHA-256 `' + digest(readFileSync(output)) + '`',
    '', checks + '检查通过。' + (values.checks || ''), ''].join('\n')
}

function deliver(work) {
  const stage = join(work, 'next')
  mkdirSync(stage)
  const exists = existsSync(current)
  const files = exists ? readdirSync(current).filter(x => x !== '.DS_Store') : []
  let backup = join(work, 'previous'), previous = '', info = title + '\n'
  check(!existsSync(join(archive, folder(version, build))), '目标 Build 已归档')
  if (files.length) {
    check(files.includes(record) && lstatSync(join(current, record)).isFile(), '当前交付缺少构建记录')
    const old = read(join(current, record))
    const header = old.split(/\r?\n/, 1)[0]
    const match = header.match(/ (\d+\.\d+\.\d+) \((DEV|BETA|RELEASE)\) · Build (\d+)$/)
    check(match && header === '# ' + name + match[0] && Number(match[3]) <= build, '无法识别当前交付，或 Build 倒退')
    if (Number(match[3]) === build) {
      check(header === title, '同一 Build 的版本或渠道不同')
      check(values.replace || (!files.includes(zip) && !(mac && files.includes(app))), '复打同平台请指定 --replace')
      for (const file of files) {
        if (file === record || file === zip || (mac && file === app)) continue
        cpSync(join(current, file), join(stage, file), { recursive: true, verbatimSymlinks: true })
      }
      info = old.split(/(?=^## )/m).filter(section => section.split(/\r?\n/, 1)[0] !== '## ' + target).join('')
    } else {
      const dir = folder(match[1], Number(match[3]))
      backup = join(archive, dir)
      check(!existsSync(backup), '归档已存在，停止交付')
      previous = old
      info += '\n[上一批 Build ' + match[3] + '](../archive/' + dir + '/' + record + ')\n'
    }
  }
  const section = prepare(stage)
  writeFileSync(join(stage, record), info.trimEnd() + '\n\n' + section)
  if (exists) {
    check(!existsSync(backup), '交付过程中归档已变化，停止交付')
    renameSync(current, backup)
  }
  try {
    if (previous) {
      const moved = previous.replace(/\]\(\.\.\/(archive\/)?/g, (_, local) => local ? '](../' : '](../../')
      const revised = join(work, record)
      writeFileSync(revised, moved)
      renameSync(revised, join(backup, record))
    }
    renameSync(stage, current)
  } catch (error) {
    if (exists) renameSync(backup, current)
    if (previous && read(join(current, record)) !== previous) writeFileSync(join(current, record), previous)
    throw error
  }
  console.log(title, target, '→', current)
}

for (const path of [current, archive, join(root, 'tmp')]) {
  if (existsSync(path)) check(lstatSync(path).isDirectory(), '交付目录必须是独立目录')
}
mkdirSync(archive, { recursive: true })
const lock = join(root, 'tmp/promote.lock')
mkdirSync(lock)
try {
  const work = mkdtempSync(join(root, 'tmp/promote-'))
  try {
    deliver(work)
  } catch (error) {
    // Never remove the old release if a rollback itself failed.
    if (!existsSync(join(work, 'previous'))) rmSync(work, { recursive: true })
    throw error
  }
  rmSync(work, { recursive: true })
} finally {
  rmSync(lock, { recursive: true })
}
