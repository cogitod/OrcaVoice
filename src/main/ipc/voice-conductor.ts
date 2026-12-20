import { app } from 'electron'
import { spawn, type ChildProcessWithoutNullStreams } from 'node:child_process'
import { existsSync } from 'node:fs'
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
let host: RpcDispatcher | undefined
let voice: ChildProcessWithoutNullStreams | undefined
export function bindVoiceRuntime(dispatcher: RpcDispatcher): void {
  host = dispatcher
}
function executable(): string {
  const root = app.isPackaged
    ? process.resourcesPath
    : join(app.getAppPath(), 'native', 'voice-macos', '.build')
  return join(root, 'Orca Voice.app', 'Contents', 'MacOS', 'OrcaVoice')
}
export function voiceInstalled(): boolean {
  return process.platform === 'darwin' && existsSync(executable())
}

// Only the bundled helper gets this inherited pipe. No listener or general RPC proxy.
export function launchOrcaVoice(): void {
  const dispatcher = host
  if (!voiceInstalled() || !dispatcher || voice) return
  const child = spawn(executable(), ['--orca-desktop'], {
    env: { HOME: app.getPath('home'), PATH: '/usr/bin:/bin' }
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
      if (child.stdin.writable) child.stdin.write(JSON.stringify({ id, result }) + '\n')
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
