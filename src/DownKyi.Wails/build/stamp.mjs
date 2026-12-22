import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { readFileSync, writeFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'
import { config, project } from './project.mjs'

const src = new URL('../', import.meta.url)
export const digest = data => createHash('sha256').update(data).digest('hex')

// An unpacked project can live inside another checkout. Never label it with that HEAD.
export function revision() {
  const git = (...args) => execFileSync('git', args, {
    cwd: src, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore']
  }).trim()
  try {
    git('ls-files', '--error-unmatch', '--', config)
    const head = git('rev-parse', '--short', 'HEAD')
    return head + (git('status', '--porcelain', '--', '.') ? '-dirty' : '')
  } catch {
    return ''
  }
}

if (import.meta.url === pathToFileURL(process.argv[1]).href && project.channel === 'DEV') {
  const [, , binary, flags, arch, output] = process.argv
  const rev = revision()
  if (!binary) {
    console.log('-X main.builtAt=' + new Date().toISOString() + (rev ? ' -X main.revision=' + rev : ''))
  } else {
    // The signed macOS executable differs from the raw linker output.
    const data = readFileSync(binary)
    const builtAt = flags.match(/main\.builtAt=(\S+)/)?.[1]
    const stampedRev = flags.match(/main\.revision=(\S+)/)?.[1] || ''
    if (!builtAt || !data.includes(builtAt) || stampedRev !== rev || (rev && !data.includes(rev))) {
      throw Error('包内构建信息与当前源码不符，请重新打包')
    }
    const receipt = { project, arch, builtAt, revision: rev, sha256: digest(data) }
    writeFileSync(output, JSON.stringify(receipt, null, 2) + '\n')
  }
}
