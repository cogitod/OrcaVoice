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
const language = model.capabilities.languages?.find(
  (code) => code === 'en' || code.startsWith('en-')
)
const baseOptions = { timestamps: 'none', ...(language ? { language } : {}) }
let options = baseOptions
const frameMs = vadModel.vadInfo.frameSamples / 16
const unfinished =
  /\b(and|but|or|because|actually|so|then|the|to|that['’]s|i['’]m|i want to|can you|if|with|uh|um)[.,…]?$/i
let prefix = ''
let segment = 0
let id = -1,
  confirmed = false,
  extending = false,
  frames = [],
  length = 0,
  voiced = 0,
  quiet = 0,
  open = false,
  stream = null,
  last = ''
function emit(kind, text = '', timing = {}) {
  process.stdout.write(`${JSON.stringify({ id, segment, kind, text, ...timing })}\n`)
}
function reset() {
  stream?.reset()
  stream = null
  frames = []
  length = voiced = quiet = 0
  confirmed = extending = open = false
  prefix = last = ''
}
emit('ready', file.split('/').at(-2) + (live ? ' · streaming' : ' · pause'))
for await (const line of createInterface({ input: process.stdin })) {
  const input = JSON.parse(line)
  if (Array.isArray(input.terms)) {
    options = { ...baseOptions }
    if (input.terms.length && model.supports?.('context_prompt')) {
      options.prompt = `${input.terms.slice(0, 64).toReversed().join(', ')}.`
    }
    continue
  }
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
      extending = false
      voiced++
      quiet = 0
    } else if (p < 0.35) {
      quiet++
      if (!open && quiet >= 3) {
        if (voiced) {
          emit('noise', '', {
            detection: Math.round(voiced * frameMs)
          })
        }
        voiced = 0
      }
    }
  }
  if (!open && voiced < (input.onset ?? 3)) {
    while (length > 6400 && frames.length > 1) {
      length -= frames.shift().length
    }
    continue
  }
  if (!open) {
    segment++
    open = true
    emit('onset', '', { detection: Math.round(voiced * frameMs) })
    if (live) {
      stream = await session.stream(options)
    }
  }
  if (!confirmed && voiced >= (input.onset ?? 3) + 2) {
    confirmed = true
    emit('speech', '', { detection: Math.round(voiced * frameMs) })
  }
  if (stream) {
    for (const audio of frames) {
      await stream.feed(audio)
    }
    frames = []
    const text = stream.text.full.trim()
    if (text && last !== text) {
      last = text
      emit('partial', prefix + text)
    }
  }
  const pause =
    input.pause || (extending || unfinished.test(last) ? 1500 : length > 96000 ? 850 : 550)
  if (quiet * frameMs < pause && length < 320000) {
    continue
  }

  const started = performance.now()
  let text, confidence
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
    const result = await session.run(audio, options)
    text = result.text.trim()
    const scores = result.segments
      .map((s) => s.p)
      .filter((p) => Number.isFinite(p) && p >= 0 && p <= 1)
    if (scores.length) {
      confidence = scores.reduce((a, b) => a + b, 0) / scores.length
    }
    // Pause-only models need a provisional decode before deciding to wait.
    if (!input.pause && unfinished.test(text) && quiet * frameMs < 1500 && length < 320000) {
      extending = true
      emit('partial', prefix + text)
      continue
    }
  }
  // Decoder chunk boundaries are not conversational turn boundaries.
  if (
    length >= 320000 &&
    quiet * frameMs < pause &&
    confirmed &&
    (confidence === undefined || confidence >= 0.35)
  ) {
    if (text) {
      prefix += `${text} `
    }
    emit('partial', prefix.trim())
    frames = []
    length = 0
    last = ''
    stream = live ? await session.stream(options) : null
    continue
  }
  text = (prefix + text).trim()
  const reason =
    voiced * frameMs < 128
      ? 'short'
      : confidence < 0.35
        ? 'confidence'
        : !text
          ? 'empty'
          : undefined
  emit(reason ? 'rejected' : 'final', reason ? '' : text, {
    reason,
    confidence,
    detection: Math.round(voiced * frameMs),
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
