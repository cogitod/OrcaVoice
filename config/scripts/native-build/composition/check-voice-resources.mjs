#!/usr/bin/env node
import assert from 'node:assert/strict'
import { accessSync, constants, lstatSync, readdirSync } from 'node:fs'
import { createRequire } from 'node:module'
import { join, resolve } from 'node:path'

const root = resolve(import.meta.dirname, '../../../..')
const require = createRequire(import.meta.url)
const manifest = require.resolve('./voice-resources.cjs')
const app = 'Orca Voice.app'
const sidecars = ['orca-breathe.node', 'orca-breathe.cjs']

function checkFile(path) {
  const stat = lstatSync(path)
  assert(stat.isFile() && stat.size > 0, `Expected a nonempty regular file: ${path}`)
}

function checkBundle(directory) {
  assert(lstatSync(directory).isDirectory(), `Expected a directory: ${directory}`)
  for (const entry of readdirSync(directory, { withFileTypes: true })) {
    const path = join(directory, entry.name)
    assert(!entry.isSymbolicLink(), `Unexpected link in Voice bundle: ${path}`)
    assert(!/^orca-breathe\./i.test(entry.name), `Memory resource inside Voice bundle: ${path}`)
    if (entry.isDirectory()) {
      checkBundle(path)
    }
  }
}

function verify(variant) {
  const embedded = variant === 'embedded'
  if (embedded) {
    process.env.ORCA_EMBED_BREATHE = '1'
  } else {
    delete process.env.ORCA_EMBED_BREATHE
  }
  delete require.cache[manifest]
  const { embedBreathe, voiceResources } = require(manifest)
  const base = `native/voice-macos/.build/${variant}`
  const directory = join(root, base)
  const expected = embedded ? [app, ...sidecars] : [app]
  assert.equal(embedBreathe, embedded)
  assert.deepEqual(
    voiceResources,
    expected.map((to) => ({ from: `${base}/${to}`, to }))
  )
  assert(lstatSync(directory).isDirectory(), `Invalid staging directory: ${directory}`)
  assert.deepEqual(readdirSync(directory).sort(), [...expected].sort(), `${variant} inventory`)
  checkBundle(join(directory, app))
  const contents = join(directory, app, 'Contents')
  const executable = join(contents, 'MacOS', 'OrcaVoice')
  checkFile(executable)
  accessSync(executable, constants.X_OK)
  checkFile(join(contents, 'Info.plist'))
  checkFile(join(contents, 'Resources', 'worker.mjs'))
  if (embedded) {
    for (const name of sidecars) {
      checkFile(join(directory, name))
    }
  }
  console.log(`PASS ${variant} Voice staging and resource manifest`)
}

const variants = process.argv.slice(2)
for (const variant of variants.length ? variants : ['public', 'embedded', 'public']) {
  assert(['public', 'embedded'].includes(variant), `Unknown Voice variant: ${variant}`)
  verify(variant)
}
