import type { OrcaRuntimeService } from '../runtime/orca-runtime'
import {
  ensureSpeechServiceFactories,
  getSpeechModelManager
} from '../speech/speech-runtime-service'
import { translateMain } from '../i18n/main-i18n'
import { app, type Menu, type MenuItemConstructorOptions } from 'electron'
import { spawnProcess } from '@orca/process-host'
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
let voice: ReturnType<typeof spawnProcess> | undefined
export function bindVoiceRuntime(dispatcher: RpcDispatcher, runtime: OrcaRuntimeService): void {
  host = { dispatcher, runtime }
}
function executable(): string {
  const root = app.isPackaged
    ? process.resourcesPath
    : join(app.getAppPath(), 'native', 'voice-macos', '.build')
  return join(root, 'Orca Voice.app', 'Contents', 'MacOS', 'OrcaVoice')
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
  void ensureSpeechServiceFactories()
    .then(() => {
      if (host?.dispatcher === dispatcher) {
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
    args: ['--orca-desktop'],
    stdio: 'pipe',
    env: {
      HOME: app.getPath('home'),
      ORCA_SPEECH_MODELS_DIR: modelsDir,
      PATH: '/usr/bin:/bin',
      ...(process.env.ORCA_BACKGROUND_LAUNCH === '1' ? { ORCA_BACKGROUND_LAUNCH: '1' } : {})
    }
  })
  voice = child
  const stop = (): void => {
    child.kill()
  }
  app.once('before-quit', stop)
  child.once('close', () => {
    voice = undefined
    app.off('before-quit', stop)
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
