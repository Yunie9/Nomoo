import { build } from 'esbuild'
import { readFileSync, writeFileSync, readdirSync } from 'node:fs'
import { createHash } from 'node:crypto'

const result = await build({entryPoints:['editor.js'], bundle:true, write:false, minify:true,
  target:'safari17', metafile:true, legalComments:'inline'})
const script = result.outputFiles[0].text.replace(/<\/script/gi, '<\\/script')
const hash = createHash('sha256').update(script).digest('base64')
const css = readFileSync('editor.css', 'utf8')
const policy = "default-src 'none'; base-uri 'none'; form-action 'none'; style-src 'unsafe-inline'; script-src 'sha256-" + hash + "'"
const html = '<!doctype html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="' +
  policy + '"><style>' + css + '</style><main></main><script>' + script + '</script>\n'
const out = process.argv[2] ?? '../../Sources'
writeFileSync(out+'/NomooMarkdown.html', html)
const packages = new Set()
for (const [file, info] of Object.entries(Object.values(result.metafile.outputs)[0].inputs)) {
  if (!info.bytesInOutput || !file.includes('node_modules/')) continue
  const match = file.match(/^(.*node_modules\/(?:@[^/]+\/)?[^/]+)/)
  if (match) packages.add(match[1])
}
const notices = [...packages].sort().map(path => {
  const meta = JSON.parse(readFileSync(path+'/package.json'))
  const license = readdirSync(path).find(name => /^licen[cs]e(?:\..*)?$/i.test(name))
  if (!license) throw Error('Missing license: ' + path)
  return meta.name+' '+meta.version+'\n'+readFileSync(path+'/'+license,'utf8').trim()
})
writeFileSync(out+'/MarkdownNotices.txt', notices.join('\n\n')+'\n')
