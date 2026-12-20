import { spawnWorkerThread } from '../worker-threads/worker-thread-spawn'
import type { Worker } from 'node:worker_threads'
import { join } from 'node:path'
import { mkdir } from 'node:fs/promises'

type Row = Record<string, unknown>
const allowed = new Set([
  'context_resume',
  'handoff_get',
  'memory_capture',
  'work_search',
  'work_get',
  'work_create',
  'work_transition',
  'work_evidence_record',
  'work_link_memory',
  'scope_summary_read',
  'system_health',
  'system_usage',
  'mesh_sync',
  'coordination_write'
])
let owner: EmbeddedBreathe | undefined

export function desktopMemory(): EmbeddedBreathe | undefined {
  return owner
}

export function startDesktopMemory(directory: string, root: string): EmbeddedBreathe {
  owner ??= new EmbeddedBreathe(directory, root)
  return owner
}

export class EmbeddedBreathe {
  private worker?: Worker
  private next = 0
  private pending = new Map<number, (value: Row | null) => void>()
  private closing = false
  private exited?: Promise<void>
  private stopped?: Promise<void>
  readonly ready: Promise<boolean>

  constructor(directory: string, root: string) {
    this.ready = this.open(directory, root).catch(() => false)
  }

  private async open(directory: string, root: string): Promise<boolean> {
    await mkdir(root, { recursive: true, mode: 0o700 })
    if (this.closing) {
      return false
    }
    const worker = spawnWorkerThread(join(directory, 'orca-breathe.cjs'), {
      name: 'orca-breathe',
      workerData: { root }
    })
    this.worker = worker
    worker.on('message', ({ id, value }: { id: number; value: Row | null }) =>
      this.pending.get(id)?.(value)
    )
    worker.on('error', () => console.warn('[voice] Embedded memory worker failed'))
    this.exited = new Promise<void>((resolve) => {
      worker.once('exit', () => {
        this.worker = undefined
        for (const finish of this.pending.values()) {
          finish(null)
        }
        resolve()
      })
    })
    const health = await this.request({ name: 'system_health', arguments: {} })
    return health?.status === 'ok' && health.kernel_ready === true && health.writer_ready === true
  }

  private request(params: Row): Promise<Row | null> {
    const worker = this.worker
    if (!worker || this.closing || this.pending.size >= 32) {
      return Promise.resolve(null)
    }
    const id = ++this.next
    return new Promise((resolve) => {
      const finish = (value: Row | null): void => {
        clearTimeout(timer)
        this.pending.delete(id)
        resolve(value)
      }
      const timer = setTimeout(() => finish(null), 8000)
      this.pending.set(id, finish)
      worker.postMessage({ id, params })
    })
  }

  async call(params: unknown): Promise<Row | null> {
    if (
      !params ||
      typeof params !== 'object' ||
      !('name' in params) ||
      typeof params.name !== 'string' ||
      !allowed.has(params.name) ||
      !('arguments' in params) ||
      !(await this.ready)
    ) {
      return null
    }
    return this.request({ name: params.name, arguments: params.arguments })
  }

  stop(): Promise<void> {
    this.closing = true
    this.stopped ??= this.close()
    return this.stopped
  }

  private async close(): Promise<void> {
    this.worker?.postMessage({ params: null })
    await this.ready
    await this.exited
    if (owner === this) {
      owner = undefined
    }
  }
}
