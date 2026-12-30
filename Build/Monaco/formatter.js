// Bundled in a separate worker from Monaco's pinned language services.
import { TextDocument } from 'vscode-languageserver-textdocument/lib/esm/main.js'
import { format as json } from 'vscode-json-languageservice/lib/esm/utils/format.js'
import { format as html } from 'vscode-html-languageservice/lib/esm/services/htmlFormatter.js'
import { format as css } from 'vscode-css-languageservice/lib/esm/services/cssFormatter.js'

self.onmessage=({data:{id,language,text,options}})=>{
  try {
    const doc=TextDocument.create('inmemory://format.'+language,language,1,text)
    const edits=language==='json'?json(doc,options):
      (language==='html'?html:css)(doc,undefined,options)
    postMessage({id,text:TextDocument.applyEdits(doc,edits)})
  } catch {
    postMessage({id,error:true})
  }
}
