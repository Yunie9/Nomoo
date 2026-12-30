let formatter, releaseTimer, serial=0
const pending=new Map()
function releaseFormatter(){
  clearTimeout(releaseTimer)
  formatter?.terminate()
  formatter=null
  for(const job of pending.values()){
    clearTimeout(job.timeout)
    job.reject(Error('failed'))
  }
  pending.clear()
}
function formatBuiltIn(language,text,options){
  clearTimeout(releaseTimer)
  if(!formatter){
    const url=URL.createObjectURL(new Blob([formatterSource],{type:'text/javascript'}))
    try { formatter=new Worker(url) } finally { URL.revokeObjectURL(url) }
    formatter.onerror=releaseFormatter
    formatter.onmessage=({data})=>{
      const job=pending.get(data.id)
      if(!job)return
      pending.delete(data.id)
      clearTimeout(job.timeout)
      if(data.error)job.reject(Error('failed'))
      else job.resolve(data.text)
      if(!pending.size)releaseTimer=setTimeout(releaseFormatter,20000)
    }
  }
  return new Promise((resolve,reject)=>{
    const id=++serial
    pending.set(id,{resolve,reject,timeout:setTimeout(releaseFormatter,10000)})
    formatter.postMessage({id,language,text,options})
  })
}

async function formatSource(slot){
  const {editor,id}=slot, model=editor.getModel(), record=tabs.get(id)
  if(!model||!record||!slot.editing||record.formatting)return false
  const selection=editor.getSelection()
  if(editor.getSelections().length!==1){
    await post(id,{formatStatus:'multiple'})
    return false
  }
  const partial=!selection.isEmpty()
  const range=partial?selection:model.getFullModelRange()
  const text=model.getValueInRange(range)
  if(!text.trim())return false
  const version=model.getVersionId(), epoch=slot.epoch
  const current=()=>slot.id===id && slot.epoch===epoch && slot.editing && !model.isDisposed() && editor.getModel()===model
  record.formatting=true
  try{
    const ext=record.ext
    const language=({json:'json',jsonc:'json',html:'html',htm:'html',css:'css',scss:'scss',less:'less'})[ext]
    let output
    if(slot.external){
      const result=await post(id,{formatInput:text})
      if(!result?.text)throw Error(result?.error||'failed')
      output=result.text
    }else{
      if(typeof language!=='string')throw Error('unsupported')
      const {tabSize,insertSpaces}=model.getOptions()
      output=await formatBuiltIn(language,text,{tabSize,insertSpaces})
    }
    if(!current())return false
    if(model.getVersionId()!==version)throw Error('changed')
    if(partial){
      if(!text.endsWith('\n'))output=output.replace(/\n$/,'')
      else if(!output.endsWith('\n'))output+='\n'
      const prefix=model.getLineContent(range.startLineNumber).slice(0,range.startColumn-1)
      if(!slot.external && prefix && !prefix.trim())output=output.replace(/\n(?=.)/g,'\n'+prefix)
    }
    if(output===text){await post(id,{formatStatus:'unchanged'});return true}
    if(!output.trim()||new TextEncoder().encode(output).length>1048576)throw Error('failed')
    const start=model.getOffsetAt(range.getStartPosition())
    const stable=editor.getSelection().equalsRange(selection)
    editor.pushUndoStop()
    const ok=editor.executeEdits('nomoo.format',[{range,text:output}],()=>{
      if(!stable)return null
      if(!partial)return [selection]
      const a=model.getPositionAt(start), b=model.getPositionAt(start+output.length)
      return [new Selection(a.lineNumber,a.column,b.lineNumber,b.column)]
    })
    editor.pushUndoStop()
    if(!ok)throw Error('failed')
    await post(id,{formatStatus:'done'})
    return true
  }catch(error){
    if(current())await post(id,{formatStatus:error.message})
    return false
  }finally{
    record.formatting=false
  }
}
