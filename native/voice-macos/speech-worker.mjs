import { statSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { pathToFileURL } from 'node:url'
import { resampleToRate } from '../../src/main/speech/stt-audio-resample.ts'

import { getGgufSpeechModelDownload } from '../../src/main/speech/speech-model-gguf-downloads.ts'
import { SILERO_VAD_MODEL } from '../../src/main/speech/model-download-catalog.ts'

const speech =
  process.env.ORCA_SPEECH_MODELS_DIR ||
  join(homedir(), 'Library/Application Support/Orca/speech-models')
function installed(id, { downloadFiles: [model] }) {
  const path = join(speech, id, model.name)
  return statSync(path, { throwIfNoEntry: false })?.size === model.sizeBytes ? path : undefined
}
const file = ['parakeet-unified-en-0.6b', 'parakeet-tdt-0.6b-v3-int8', 'parakeet-tdt-0.6b-v2-int8']
  .map((id) => installed(id, getGgufSpeechModelDownload(id)))
  .find(Boolean)
const silero = installed(SILERO_VAD_MODEL.id, SILERO_VAD_MODEL)
if (!file || !silero) {
  throw new Error('Install Parakeet and Silero in Orca Voice settings.')
}
const entry =
  process.argv[2] ??
  '/Applications/Orca.app/Contents/Resources/node_modules/transcribe-cpp/dist/index.js'
const lib = await import(pathToFileURL(entry).href)
await lib.initialize()
const model = await lib.TranscribeModel.load(file)
const vadModel = await lib.TranscribeModel.load(silero)
const session = model.createSession({ nThreads: 4 })
const vad = vadModel.createVadSession({ nThreads: 1 })
const live = model.capabilities.supportsStreaming
let id = -1,
  frames = [],
  length = 0,
  voiced = 0,
  quiet = 0,
  open = false,
  stream = null,
  last = ''
function emit(kind, text = '', timing = {}) {
  process.stdout.write(`${JSON.stringify({ id, kind, text, ...timing })}\n`)
}
function reset() {
  stream?.reset()
  stream = null
  frames = []
  length = voiced = quiet = 0
  open = false
  last = ''
}
emit('ready', file.split('/').at(-2) + (live ? ' · streaming' : ' · pause'))
for await (const line of createInterface({ input: process.stdin })) {
  const input = JSON.parse(line)
  if (input.id !== id) {
    reset()
    await vad.streamReset()
    id = input.id
  }
  const data = Buffer.from(input.pcm, 'base64')
  const samples = resampleToRate(
    new Float32Array(data.buffer, data.byteOffset, data.byteLength / 4),
    input.rate,
    16000
  )
  frames.push(samples)
  length += samples.length
  const { probs } = await vad.streamFeed(samples)
  for (const p of probs) {
    if (p >= 0.5) {
      voiced++
      quiet = 0
    } else if (p < 0.35) {
      quiet++
      if (!open && quiet >= 3) {
        voiced = 0
      }
    }
  }
  const frameMs = vadModel.vadInfo.frameSamples / 16
  if (!open && voiced < (input.onset ?? 3)) {
    while (length > 6400 && frames.length > 1) {
      length -= frames.shift().length
    }
    continue
  }
  if (!open) {
    open = true
    emit('onset', '', { detection: Math.round(voiced * frameMs) })
    if (live) {
      stream = await session.stream({ timestamps: 'none' })
    }
  }
  if (stream) {
    for (const audio of frames) {
      await stream.feed(audio)
    }
    frames = []
    const text = stream.text.full.trim()
    if (text && last !== text) {
      last = text
      emit('partial', text)
    }
  }
  const trailing = /\b(and|but|or|because|actually|so|then|the|to)$/i.test(last)
  const pause = input.pause || (trailing || length > 96000 ? 850 : 550)
  if (quiet * frameMs < pause && length < 320000) {
    continue
  }
  const started = performance.now()
  let text
  if (stream) {
    await stream.finalize()
    text = stream.text.full.trim()
  } else {
    const audio = new Float32Array(length)
    let offset = 0
    for (const frame of frames) {
      audio.set(frame, offset)
      offset += frame.length
    }
    text = (await session.run(audio, { timestamps: 'none' })).text.trim()
  }
  emit('final', text, {
    silence: Math.round(quiet * frameMs),
    decode: Math.round(performance.now() - started)
  })
  reset()
}
reset()
vad.dispose()
session.dispose()
vadModel.dispose()
model.dispose()
