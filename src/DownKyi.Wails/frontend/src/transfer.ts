import type { Job } from '../bindings/downkyinext.local/app/queue/models'

export function transferring(job: Job) {
  return job.status === 'running' && job.stage === 'downloading'
}
