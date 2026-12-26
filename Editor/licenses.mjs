// Writes ACKNOWLEDGEMENTS.md, at the top of the project: the open source
// packages that are bundled into the editor, each with a link to the terms
// it comes under, which are written into Licenses/ next to it. The app has
// a copy of both and shows the list from Help > Acknowledgements: that the
// terms go with every copy of the app is what they ask for.
import { mkdir, readFile, readdir, rm, writeFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('.', import.meta.url))
const lock = JSON.parse(await readFile(`${root}package-lock.json`, 'utf8'))

const MIT = (holder) => `MIT License

Copyright (c) ${holder}

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.`

const nameOf = (person) =>
  typeof person === 'string' ? person.replace(/\s*<.*$/, '').replace(/\s*\(.*$/, '') : person?.name

const packages = []
for (const [path, entry] of Object.entries(lock.packages)) {
  // What is only there to build and test the editor is not in the app.
  if (!path || entry.dev) continue
  const directory = `${root}${path}/`
  const manifest = JSON.parse(await readFile(`${directory}package.json`, 'utf8'))
  const license =
    manifest.license ?? (manifest.licenses ?? []).map((one) => one.type).join(' OR ') ?? 'UNKNOWN'

  const files = await readdir(directory)
  const file = files.find((name) => /^(licen[cs]e|copying)(\.|$)/i.test(name))
  let text = file ? (await readFile(directory + file, 'utf8')).trim() : null
  if (!text && /^MIT$/i.test(license)) text = MIT(nameOf(manifest.author) ?? `the authors of ${manifest.name}`)
  if (!text) text = `Licensed under ${license}.`

  packages.push({ name: manifest.name, version: manifest.version, license, text })
}

packages.sort((a, b) => a.name.localeCompare(b.name))
const unknown = packages.filter((one) => !one.license || one.license === 'UNKNOWN')
if (unknown.length > 0) {
  console.error(`No license named for: ${unknown.map((one) => one.name).join(', ')}`)
  process.exit(1)
}

// A package can be in the editor in more than one version. It is named
// once, and its terms are given once unless they differ between versions.
const terms = new Map()
for (const one of packages) {
  const texts = terms.get(one.name) ?? []
  if (!texts.includes(one.text)) texts.push(one.text)
  terms.set(one.name, texts)
}

// One file of terms for each package, in a folder next to the list.
const top = `${root}../`
const fileOf = (name) => `${name.replaceAll('/', '-')}.txt`
await rm(`${top}Licenses`, { recursive: true, force: true })
await mkdir(`${top}Licenses`)

const lines = [
  '# Acknowledgements',
  '',
  `Marque is built on the work of others. Its styled editor is [Milkdown](https://milkdown.dev), on top of ProseMirror and remark. These open-source packages are part of the app. Each package listed links to its license.`,
  '',
]
const taken = new Set()
for (const [name, texts] of terms) {
  const file = fileOf(name)
  if (taken.has(file.toLowerCase())) {
    console.error(`Two packages would have their terms in ${file}`)
    process.exit(1)
  }
  taken.add(file.toLowerCase())
  await writeFile(`${top}Licenses/${file}`, `${texts.join('\n\n----\n\n')}\n`)
  lines.push(`- [${name}](Licenses/${file})`)
}
lines.push('')

await writeFile(`${top}ACKNOWLEDGEMENTS.md`, lines.join('\n'))
console.log(`  ACKNOWLEDGEMENTS.md  ${terms.size} packages, their terms in Licenses/`)
