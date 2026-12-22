import type { OrcaRuntimeService } from '../runtime/orca-runtime'
import {
  ensureSpeechServiceFactories,
  getSpeechModelManager
} from '../speech/speech-runtime-service'
import { translateMain } from '../i18n/main-i18n'
import { app, type Menu, type MenuItemConstructorOptions } from 'electron'
import { spawnProcess } from '@orca/process-host'
import { isHostShuttingDown } from '../startup/quit/host-shutdown-state'
import {
  desktopMemory,
  legacyVoiceMemory,
  setLegacyVoiceMemory,
  startDesktopMemory
} from './embedded-breathe'
import { closeCodexBriefs } from './embedded-codex-memory'
import { codexVoiceScope } from '../codex/structured/launch/codex-voice-memory'
import { access } from 'node:fs/promises'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { randomUUID } from 'node:crypto'
import type { RpcDispatcher } from '../runtime/rpc/dispatcher'
import {
  desktopRuntimeCaller,
  DESKTOP_RENDERER_RUNTIME_CLIENT_CAPABILITIES
} from './runtime-client/desktop-renderer-runtime-capabilities'
import { ORCHESTRATION_CONTRACT_VERSION } from '../../shared/orchestration/orchestration-runtime-capabilities'

const methods = new Set([
  'memory.searchProject',
  'memory.call',
  'agent.list',
  'agent.read',
  'agent.wait',
  'agent.send',
  'bots.list',
  'bots.groups.list',
  'bots.groups.send',
  'bots.items.owner.list',
  'bots.items.owner.comment'
])
let host: { dispatcher: RpcDispatcher; runtime: OrcaRuntimeService } | undefined
let launching = false
let stopping = false
let voice: ReturnType<typeof spawnProcess> | undefined
async function installed(path: string): Promise<boolean> {
  try {
    await access(path)
    return true
  } catch (error) {
    if (error && typeof error === 'object' && 'code' in error && error.code === 'ENOENT') {
      return false
    }
    throw error
  }
}

export async function bindVoiceRuntime(
  dispatcher: RpcDispatcher,
  runtime: OrcaRuntimeService
): Promise<void> {
  try {
    await startVoiceRuntime(dispatcher, runtime)
  } catch {
    console.warn('[voice] Cannot verify Voice installation or memory ownership')
  }
}

async function startVoiceRuntime(
  dispatcher: RpcDispatcher,
  runtime: OrcaRuntimeService
): Promise<void> {
  if (process.platform !== 'darwin' || stopping || isHostShuttingDown()) {
    return
  }
  const legacy = join(
    app.getPath('home'),
    'Library',
    'LaunchAgents',
    'com.cogitod.breathe-mcp.plist'
  )
  const directory = resourceDirectory()
  const [bundled, addon, worker] = await Promise.all([
    installed(executable()),
    installed(join(directory, 'orca-breathe.node')),
    installed(join(directory, 'orca-breathe.cjs'))
  ])
  const hasProvider = addon && worker && (app.isPackaged || process.env.ORCA_EMBED_BREATHE === '1')
  const external = hasProvider && !process.env.ORCA_BREATHE_ROOT && (await installed(legacy))
  if (!bundled || stopping || isHostShuttingDown()) {
    return
  }
  host = { dispatcher, runtime }
  setLegacyVoiceMemory(external)
  if (external) {
    console.warn('[voice] Existing Breathe LaunchAgent retained pending data handover')
  } else if (hasProvider) {
    const root =
      process.env.ORCA_BREATHE_ROOT ?? join(app.getPath('appData'), 'Orca Voice', 'Breathe')
    const memory = startDesktopMemory(resourceDirectory(), root)
    void memory.ready.then((ready) => {
      if (!ready && !stopping) {
        console.warn('[voice] Embedded memory unavailable. Check root ownership and installation.')
      }
    })
  } else if (addon || worker || (!app.isPackaged && process.env.ORCA_EMBED_BREATHE === '1')) {
    console.warn('[voice] Incomplete memory installation. Starting Voice without memory.')
  }
  launchOrcaVoice()
}

export async function shutdownOrcaVoice(): Promise<void> {
  stopping = true
  setLegacyVoiceMemory(false)
  host = undefined
  const child = voice
  const closed = child
    ? new Promise<void>((resolve) => {
        const deadline = setTimeout(() => child.kill('SIGKILL'), 2500)
        child.once('close', () => {
          clearTimeout(deadline)
          resolve()
        })
        child.kill()
      })
    : Promise.resolve()
  await Promise.all([closed, closeCodexBriefs()])
  await desktopMemory()?.stop()
}

function resourceDirectory(): string {
  return app.isPackaged
    ? process.resourcesPath
    : join(
        app.getAppPath(),
        'native',
        'voice-macos',
        '.build',
        process.env.ORCA_EMBED_BREATHE === '1' ? 'embedded' : 'public'
      )
}
function executable(): string {
  return join(resourceDirectory(), 'Orca Voice.app', 'Contents', 'MacOS', 'OrcaVoice')
}
export function voiceMenuItems(): MenuItemConstructorOptions[] {
  return process.platform === 'darwin'
    ? [
        {
          id: 'orca-voice',
          visible: false,
          label: translateMain('menu.orcaVoice', 'Orca Voice'),
          click: launchOrcaVoice
        }
      ]
    : []
}

export function revealInstalledVoice(menu: Menu): void {
  const item = menu.getMenuItemById('orca-voice')
  if (item) {
    void access(executable()).then(
      () => {
        item.visible = true
      },
      () => {
        item.visible = false
      }
    )
  }
}

// Only the bundled helper gets this inherited pipe. No listener or general RPC proxy.
function launchOrcaVoice(): void {
  if (process.platform !== 'darwin' || !host || voice || launching) {
    return
  }
  const { dispatcher, runtime } = host
  launching = true
  void Promise.all([ensureSpeechServiceFactories(), desktopMemory()?.ready])
    .then(() => {
      if (host?.dispatcher === dispatcher && !isHostShuttingDown()) {
        startHelper(dispatcher, getSpeechModelManager(runtime.requireStore()).getModelsDir())
      }
    })
    .catch((error: unknown) => console.warn('[voice] Failed to start Orca Voice', error))
    .finally(() => {
      launching = false
    })
}

function startHelper(dispatcher: RpcDispatcher, modelsDir: string): void {
  const child = spawnProcess({
    program: executable(),
    args: [
      '--orca-desktop',
      ...(desktopMemory() ? ['--embedded-memory'] : []),
      ...(legacyVoiceMemory ? ['--legacy-memory'] : [])
    ],
    stdio: 'pipe',
    env: {
      HOME: app.getPath('home'),
      ...(process.env.CFFIXED_USER_HOME
        ? { CFFIXED_USER_HOME: process.env.CFFIXED_USER_HOME }
        : {}),
      ORCA_SPEECH_MODELS_DIR: modelsDir,
      PATH: '/usr/bin:/bin',
      ...(process.env.ORCA_BACKGROUND_LAUNCH === '1' ? { ORCA_BACKGROUND_LAUNCH: '1' } : {})
    }
  })
  voice = child
  const stop = (): void => {
    child.kill()
  }
  child.once('close', () => {
    voice = undefined
  })
  child.on('error', stop)
  child.stdin.on('error', stop)
  child.stderr.resume()
  const lines = createInterface({ input: child.stdout })
  const connectionId = randomUUID()
  lines.on('line', (line) => {
    if (line.length > 65536) {
      stop()
      return
    }
    let request: { id: string; method: string; params?: unknown }
    try {
      request = JSON.parse(line)
    } catch {
      return
    }
    if (!request || typeof request.id !== 'string' || !methods.has(request.method)) {
      stop()
      return
    }
    const { method, id, params } = request
    const reply = (result: unknown): void => {
      if (child.stdin.writable) {
        child.stdin.write(`${JSON.stringify({ id, result })}\n`)
      }
    }
    if (method === 'memory.call' || method === 'memory.searchProject') {
      const memory = desktopMemory()
      if (!memory) {
        reply(null)
        return
      }
      const request =
        method === 'memory.searchProject'
          ? memory.searchProject(params, codexVoiceScope)
          : memory.call(params)
      void request.then(reply, () => reply(null))
      return
    }
    void dispatcher
      .dispatch(
        {
          id,
          method,
          params,
          authToken: 'desktop-ipc',
          orchestrationContractVersion: ORCHESTRATION_CONTRACT_VERSION,
          ...(method === 'agent.send' ? { orchestrationRequestId: id } : {})
        },
        {
          clientId: 'desktop-voice',
          connectionId,
          clientKind: 'runtime',
          ...desktopRuntimeCaller(method),
          clientCapabilities: DESKTOP_RENDERER_RUNTIME_CLIENT_CAPABILITIES
        }
      )
      .then(
        (response) => reply(response.ok ? response.result : null),
        () => reply(null)
      )
  })
}
