import { existsSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { pathToFileURL } from 'node:url'
import { resampleToRate } from '../../src/main/speech/stt-audio-resample.ts'

const speech = join(homedir(), 'Library/Application Support/Orca/speech-models')
const roots = [
  join(homedir(), 'Library/Application Support/Orca Voice/models'),
  join(speech, 'parakeet-unified-en-0.6b')
]
const file =
  roots
    .map((root) => join(root, 'parakeet-unified-en-0.6b-Q8_0.gguf'))
    .find((path) => existsSync(path)) ??
  join(speech, 'parakeet-tdt-0.6b-v3-int8/parakeet-tdt-0.6b-v3-Q8_0.gguf')
const silero = join(speech, 'silero-vad-v6.2/silero-vad-v6.2-F32.gguf')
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
function emit(kind, text = '') {
  process.stdout.write(JSON.stringify({ id, kind, text }) + '\n')
}
function reset() {
  stream?.reset()
  stream = null
  frames = []
  length = voiced = quiet = 0
  open = false
  last = ''
}
emit('ready', live ? 'streaming' : 'pause')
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
      if (!open && quiet >= 3) voiced = 0
    }
  }
  if (!open && voiced < 3) {
    while (length > 6400 && frames.length > 1) length -= frames.shift().length
    continue
  }
  if (!open) {
    open = true
    emit('onset')
    if (live) stream = await session.stream({ timestamps: 'none' })
  }
  if (stream) {
    for (const audio of frames) await stream.feed(audio)
    frames = []
    const text = stream.text.full.trim()
    if (text && last !== text) {
      last = text
      emit('partial', text)
    }
  }
  if (quiet * vadModel.vadInfo.frameSamples < 12000 && length < 320000) continue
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
  emit('final', text || last)
  reset()
}
reset()
vad.dispose()
session.dispose()
vadModel.dispose()
model.dispose()
