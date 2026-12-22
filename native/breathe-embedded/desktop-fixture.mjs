import { app } from 'electron'
import { bindVoiceRuntime, shutdownOrcaVoice } from '../../src/main/ipc/voice-conductor'
import { desktopMemory } from '../../src/main/ipc/embedded-breathe'
import { setSpeechServiceFactories } from '../../src/main/speech/speech-runtime-service'
import { codexBriefConfig, revokeCodexBrief } from '../../src/main/ipc/embedded-codex-memory'
import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { StreamableHTTPClientTransport } from '@modelcontextprotocol/sdk/client/streamableHttp.js'
import assert from 'node:assert/strict'
import { setTimeout as wait } from 'node:timers/promises'
import { join } from 'node:path'
import { spawn } from 'node:child_process'
import { createInterface } from 'node:readline'
import { once } from 'node:events'
import { mkdir, writeFile, realpath } from 'node:fs/promises'
import {
  codexVoiceScope,
  deliverCodexTools
} from '../../src/main/codex/structured/launch/codex-voice-memory'
import { homedir } from 'node:os'
const home = process.env.HOME
assert(process.env.ORCA_BACKGROUND_LAUNCH === '1' && process.env.ORCA_FIXTURE)
assert(
  home === homedir() && process.env.CFFIXED_USER_HOME === home && home.includes('/orca-lifecycle-')
)
app.dock?.hide()
app.setPath('home', home)
app.setPath('appData', join(home, 'Library/Application Support'))
app.setPath('userData', home)
app.setAppPath(process.cwd())
let count = 0
const dispatcher = {
  dispatch: async ({ method }) => {
    if (method === 'agent.list') {
      count++
    }
    return { ok: true, result: { agents: [], bots: [], groups: [], items: [] } }
  }
}
async function main() {
  await app.whenReady()
  setSpeechServiceFactories({ createModelManager: () => ({ getModelsDir: () => home }) })
  const isPublic = process.env.ORCA_FIXTURE === 'public'
  if (isPublic) {
    await mkdir(join(home, 'Library/LaunchAgents'), { recursive: true })
    await writeFile(join(home, 'Library/LaunchAgents/com.cogitod.breathe-mcp.plist'), '')
  }
  await bindVoiceRuntime(dispatcher, { requireStore: () => ({ getSettings: () => ({}) }) })
  const memory = desktopMemory()
  if (isPublic) {
    assert.equal(memory, undefined)
    for (let i = 0; i < 120 && !count; i++) {
      await wait(50)
    }
    assert(count > 0, 'No public Voice agent.list received')
    const launch = await resolveLaunch(await realpath(join(home, 'project')))
    assert.equal(launch.config, undefined)
    assert.equal(launch.developerInstructions, null)
    console.log('Public Voice started without memory despite existing mapping and legacy plist')
    return
  }
  assert(memory)
  if (process.env.ORCA_FIXTURE === 'early') {
    return
  }
  assert.equal(await memory.ready, true)
  console.log('Embedded memory ready')
  for (let i = 0; i < 120 && !count; i++) {
    await wait(50)
  }
  assert(count > 0, 'No Voice agent.list received')
  let read = false
  for (let attempt = 0; attempt < 40 && !read; attempt++) {
    const usage = await memory.call({ name: 'system_usage', arguments: { days: 1 } })
    read = JSON.stringify(usage.tools).includes('scope_summary_read')
    if (!read) {
      await wait(50)
    }
  }
  assert(read)
  const scope = 'OrcaFixture'
  if (process.env.ORCA_FIXTURE === 'restart') {
    const resumed = await memory.call({
      name: 'context_resume',
      arguments: { scope, limit: 3, brief: true }
    })
    assert.equal(resumed.recent[0].title, 'Fixture')
    const folder = await realpath(join(home, 'project'))
    const query = 'Orchidtrail'
    const args = { folder, query }
    assert.equal(await memory.call({ name: 'memory_search', arguments: { query } }), null)
    assert.equal(await memory.searchProject({ ...args, scopes: ['Other'] }, codexVoiceScope), null)
    assert.equal(await memory.searchProject({ folder: home, query }, codexVoiceScope), null)
    let reads = 0
    assert.equal(await memory.searchProject(args, async () => (++reads === 1 ? scope : null)), null)
    const result = await memory.searchProject(args, codexVoiceScope)
    assert.equal(result?.scope, scope)
    assert.deepEqual(
      result.records.map((row) => row.excerpt),
      ['Orchidtrail uses TSV']
    )
    console.log('Project search restored an older decision and excluded the other project')
    console.log('Restart restored the decision')
    return
  }
  for (const [project, content] of [
    [scope, 'Orchidtrail uses TSV'],
    ['Other', 'Orchidtrail uses CSV']
  ]) {
    assert(
      (
        await memory.call({
          name: 'memory_capture',
          arguments: { scope: project, kind: 'decision', title: 'Orchidtrail', content }
        })
      )?.id
    )
  }
  const saved = await memory.call({
    name: 'memory_capture',
    arguments: { scope, kind: 'decision', title: 'Fixture', content: 'test-local' }
  })
  assert(saved.id)
  await codex(scope, saved.id)
  let active = true
  const cfg = await codexBriefConfig('fixture', scope, async () => active)
  const url = new URL(cfg['mcp_servers.orca_memory.url'])
  const client = new Client({ name: 'orca-fixture', version: '1' })
  const transport = new StreamableHTTPClientTransport(url, {
    requestInit: { headers: cfg['mcp_servers.orca_memory.http_headers'] }
  })
  await client.connect(transport)
  const tools = await client.listTools()
  assert.deepEqual(
    tools.tools.map((t) => t.name),
    ['context_resume']
  )
  const response = await client.callTool({ name: 'context_resume', arguments: {} })
  assert.equal(JSON.parse(response.content[0].text).recent[0].id, saved.id)
  const refused = async (args) => {
    try {
      const result = await client.callTool({ name: 'context_resume', arguments: args })
      return result.isError === true
    } catch {
      return true
    }
  }
  assert(await refused({ scope: 'Other' }))
  active = false
  assert(await refused({}))
  active = true
  revokeCodexBrief('fixture')
  assert(await refused({}))
  await client.close()
  console.log('Scoped MCP recall, foreign scope rejection, disconnect and revocation passed')
}
const timer = setTimeout(() => app.exit(2), 30000)
main()
  .then(
    () => 0,
    (e) => {
      console.error(e)
      return 1
    }
  )
  .then(async (code) => {
    await shutdownOrcaVoice()
    assert.equal(desktopMemory(), undefined)
    clearTimeout(timer)
    console.log('Teardown complete')
    app.exit(code)
  })
async function codex(scope, id) {
  const folder = await realpath(`${homedir()}/project`)
  const home = `${homedir()}/codex`
  await mkdir(home, { recursive: true })
  await writeFile(
    `${homedir()}/Library/Application Support/Orca Voice/codex-projects.json`,
    JSON.stringify({ [folder]: scope })
  )
  const launch = await resolveLaunch(folder)
  assert(launch.config?.['mcp_servers.orca_memory.url'])
  await checkCodex(folder, home, launch, id)
}
function resolveLaunch(folder) {
  return deliverCodexTools(
    {
      record: { location: { executionHostId: 'local', wslDistro: null }, sessionId: 'codex-check' }
    },
    { servers: [], hostNames: new Set() },
    folder,
    false,
    async () => [],
    null
  )
}
async function checkCodex(folder, home, launch, id) {
  const child = spawn('codex', ['app-server'], {
    cwd: folder,
    stdio: 'pipe',
    env: {
      HOME: homedir(),
      PATH: '/usr/bin:/bin:/opt/homebrew/bin',
      CODEX_HOME: home,
      ORCA_BACKGROUND_LAUNCH: '1'
    }
  })
  child.stderr.resume()
  let seq = 0
  const queue = new Map()
  const exit = once(child, 'exit')
  const out = createInterface({ input: child.stdout })
  out.on('line', (line) => {
    const row = JSON.parse(line)
    if (queue.has(row.id)) {
      queue.get(row.id)(row)
    }
  })
  const request = (method, params) =>
    new Promise((resolve, reject) => {
      const key = ++seq
      const timer = setTimeout(() => reject(new Error(`timeout ${method}`)), 12000)
      queue.set(key, (row) => {
        clearTimeout(timer)
        queue.delete(key)
        if (row.error) {
          reject(new Error(`${method} ${row.error.code}`))
        } else {
          resolve(row.result)
        }
      })
      child.stdin.write(`${JSON.stringify({ id: key, method, params })}\n`)
    })
  try {
    await request('initialize', {
      clientInfo: { name: 'orca_desktop', version: '1' },
      capabilities: { experimentalApi: true }
    })
    child.stdin.write('{"method":"initialized"}\n')
    const thread = await request('thread/start', {
      cwd: folder,
      threadSource: 'user',
      sandbox: 'read-only',
      approvalPolicy: 'never',
      config: launch.config,
      developerInstructions: launch.developerInstructions,
      ephemeral: true
    })
    const threadId = thread.thread.id
    const status = await request('mcpServerStatus/list', { threadId, detail: 'toolsAndAuthOnly' })
    const server = status.data.find((s) => s.name === 'orca_memory')
    console.log('Codex tools:', Object.keys(server?.tools ?? {}))
    assert(server?.tools?.context_resume)
    const result = await request('mcpServer/tool/call', {
      threadId,
      server: 'orca_memory',
      tool: 'context_resume',
      arguments: {}
    })
    assert(JSON.stringify(result).includes(id))
    console.log('PASS fresh Codex app-server retrieved same decision')
  } finally {
    child.stdin.end()
    if (child.exitCode === null) {
      child.kill()
    }
    await exit
  }
}
