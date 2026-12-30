// Rebuild with node build.mjs /absolute/path/to/node_modules. No npm at app build or runtime.
import {readFileSync as read, writeFileSync as write} from 'node:fs'
import {createHash} from 'node:crypto'
import {createRequire} from 'node:module'
import {resolve} from 'node:path'
import {fileURLToPath} from 'node:url'
const modules = resolve(process.argv[2])
const require = createRequire(modules + '/entry.js')
const esbuild = require(modules + '/esbuild')
const languages = 'swift kotlin java javascript typescript python rust go cpp shell yaml html css sql markdown ruby scala objective-c csharp xml dockerfile ini'.split(' ')
const features = 'bracketMatching smartSelect folding comment multicursor find codicon diffEditor clipboard contextmenu indentation linesOperations wordOperations wordPartOperations gotoLine'.split(' ')
const root = fileURLToPath(new URL('../../Sources/',import.meta.url))
const pins = JSON.parse(read(new URL('package.json',import.meta.url),'utf8')).dependencies
for(const [name,version] of Object.entries(pins)){
  if(require(modules+'/'+name+'/package.json').version !== version) throw Error('Expected '+name+' '+version)
}
const bundle = contents => esbuild.buildSync({
  stdin:{contents, resolveDir:modules}, nodePaths:[modules], bundle:true, minify:true,
  legalComments:'inline', loader:{'.ttf':'dataurl'}, write:false, outfile:'editor.js'
}).outputFiles
const worker = bundle("import 'monaco-editor/editor/editor.worker.js'")[0].text
const external=modules+'/monaco-editor/esm/external'
const formatter=esbuild.buildSync({
  stdin:{contents:read(new URL('formatter.js',import.meta.url),'utf8'),resolveDir:external},
  alias:Object.fromEntries(['vscode-languageserver-textdocument','vscode-json-languageservice','vscode-html-languageservice','vscode-css-languageservice'].map(name=>[name,external+'/'+name])),
  bundle:true,minify:true,write:false,legalComments:'inline',target:'safari17'
}).outputFiles[0].text
const imports = [...features.map(x=>"import 'monaco-editor/features/"+x+"/register.js'"),
                 ...languages.map(x=>"import 'monaco-editor/languages/definitions/"+x+"/register.js'")].join('\n')
const files=bundle(imports+'\nconst workerSource='+JSON.stringify(worker)+';\nconst formatterSource='+JSON.stringify(formatter)+';\n'+read(new URL('formatAction.js',import.meta.url),'utf8')+'\n'+read(new URL('editor.js',import.meta.url),'utf8'))
const css=files.find(f=>f.path.endsWith('.css')).text
const js=files.find(f=>f.path.endsWith('.js')).text.replace(/<\/script/gi,'<\\/script')
const hash=createHash('sha256').update(js).digest('base64')
const policy="default-src 'none'; base-uri 'none'; form-action 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; worker-src blob:; script-src 'sha256-"+hash+"'"
write(root+'NomooCode.html','<!doctype html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="'+policy+'"><style>'+css+
  'html,body{margin:0;overflow:hidden;background:transparent;color-scheme:light dark}.slot{position:absolute;overflow:hidden}.nomoo-link{text-decoration:underline;cursor:pointer!important}</style><body><script>'+js+'</script>')
write(root+'MonacoNotices.txt',['monaco-editor/LICENSE','monaco-editor/ThirdPartyNotices.txt','marked/LICENSE.md','dompurify/LICENSE','dompurify/LICENSE-MPL'].map(p=>p+'\n'+read(modules+'/'+p,'utf8')).join('\n\n'))
