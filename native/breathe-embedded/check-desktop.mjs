import { build } from 'esbuild'
import { execFileSync } from 'node:child_process'
import { mkdtemp, mkdir, rm, symlink } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { createRequire } from 'node:module'

const root = resolve(import.meta.dirname, '../..')
const home = await mkdtemp(join(tmpdir(), 'orca-lifecycle-'))
const entry = join(home, 'check.cjs')
try {
  const require = createRequire(import.meta.url)
  require.resolve('@orca/process-host')
  const electron = process.env.ORCA_TEST_ELECTRON || require('electron')
  await mkdir(join(home, 'project'))
  await mkdir(join(home, 'Library/Application Support'), { recursive: true })
  await symlink(join(root, 'node_modules'), join(home, 'node_modules'), 'dir')
  await build({
    entryPoints: [join(import.meta.dirname, 'desktop-fixture.mjs')],
    bundle: true,
    platform: 'node',
    packages: 'external',
    format: 'cjs',
    outfile: entry
  })
  for (const mode of ['early', 'normal', 'restart', 'public']) {
    execFileSync(electron, [entry], {
      cwd: root,
      stdio: 'inherit',
      timeout: 45000,
      env: {
        PATH: process.env.PATH,
        HOME: home,
        CFFIXED_USER_HOME: home,
        ORCA_BACKGROUND_LAUNCH: '1',
        ORCA_FIXTURE: mode,
        ...(mode === 'public'
          ? {}
          : { ORCA_EMBED_BREATHE: '1', ORCA_BREATHE_ROOT: join(home, 'fixture') })
      }
    })
  }
} finally {
  await rm(home, { recursive: true, force: true })
}
