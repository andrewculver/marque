// Bundles the WYSIWYG editor into Editor/dist, which the app build copies
// into Marque.app/Contents/Resources/editor.
import * as esbuild from 'esbuild'
import { cp, mkdir } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'

const watch = process.argv.includes('--watch')
const root = fileURLToPath(new URL('.', import.meta.url))
const outdir = `${root}dist`

const options = {
  absWorkingDir: root,
  entryPoints: [
    { in: 'src/main.js', out: 'editor' },
    { in: 'src/editor.css', out: 'editor' },
  ],
  bundle: true,
  format: 'iife',
  target: ['safari17'],
  minify: !watch,
  sourcemap: watch ? 'inline' : false,
  legalComments: 'none',
  outdir,
  logLevel: 'info',
}

await mkdir(outdir, { recursive: true })
await cp(`${root}src/index.html`, `${outdir}/index.html`)

if (watch) {
  const context = await esbuild.context(options)
  await context.watch()
} else {
  await esbuild.build(options)
}
