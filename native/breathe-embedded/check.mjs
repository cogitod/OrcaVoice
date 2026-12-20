import assert from 'node:assert/strict'
import { once } from 'node:events'
import { Worker } from 'node:worker_threads'
import { mkdtemp, rm } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import { tmpdir } from 'node:os'

const root = await mkdtemp(join(tmpdir(), 'orca-embedded-check-'))
const entry = resolve(process.argv[2], 'orca-breathe.cjs')
const start = () => new Worker(entry, { workerData: { root } })
let id = 0
function request(worker, name, args = {}) {
  const key = ++id
  return new Promise((resolve, reject) => {
    const receive = (message) => {
      if (message.id !== key) {
        return
      }
      worker.off('message', receive)
      worker.off('error', reject)
      resolve(message.value)
    }
    worker.on('message', receive)
    worker.once('error', reject)
    worker.postMessage({ id: key, params: { name, arguments: args } })
  })
}
async function close(worker) {
  const exit = once(worker, 'exit')
  worker.postMessage({ params: null })
  assert.deepEqual(await exit, [0])
}
let worker = start()
try {
  assert.equal((await request(worker, 'system_health'))?.status, 'ok')
  const competing = start()
  const [error] = await once(competing, 'error')
  assert.match(error.message, /owner|lock|held|already/i)
  const scope = 'Fixture'
  const context = { scope, brief: true, limit: 3 }
  const saved = await request(worker, 'memory_capture', {
    scope,
    kind: 'decision',
    title: 'Fixture bird',
    content: 'kestrel'
  })
  assert.ok(saved?.id)
  const reads = await Promise.all(
    [scope, scope, 'Unrelated'].map((scope) =>
      request(worker, 'context_resume', { ...context, scope })
    )
  )
  assert.deepEqual(
    reads.map((x) => x.recent.some((r) => r.id === saved.id)),
    [true, true, false]
  )
  await close(worker)
  worker = start()
  assert.equal((await request(worker, 'context_resume', context)).recent[0].id, saved.id)
  await close(worker)
  worker = start()
  await close(worker)
  console.log(
    'PASS embedded health, exclusive ownership, queued reads, scope filtering, restart, immediate quit'
  )
} finally {
  await worker.terminate()
  await rm(root, { recursive: true, force: true })
}
