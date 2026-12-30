import {editor as M, languages as L, Range, Selection, KeyCode, KeyMod} from 'monaco-editor/editor/editor.api.js'

let workerURL, focusRevision=0
globalThis.MonacoEnvironment = {getWorker() {
  workerURL ??= URL.createObjectURL(new Blob([workerSource], {type:'text/javascript'}))
  return new Worker(workerURL)
}}
const light = matchMedia('(prefers-color-scheme: light)')
const contrast = matchMedia('(prefers-contrast: more)')
for (const base of ['vs','vs-dark','hc-black','hc-light']) {
  M.defineTheme('glass-'+base,{base,inherit:true,rules:[],colors:{'editor.background':'#00000000','editorGutter.background':'#00000000'}})
}
function updateTheme() {
  const base = contrast.matches ? (light.matches ? 'hc-light' : 'hc-black') : (light.matches ? 'vs' : 'vs-dark')
  M.setTheme('glass-'+base)
}
light.addEventListener('change',updateTheme)
contrast.addEventListener('change',updateTheme)
updateTheme()
L.register({id:'json', extensions:['.json','.jsonc']})
L.setMonarchTokensProvider('json',{tokenizer:{root:[
  [/"(?:\\.|[^"\\])*"(?=\s*:)/,'string.key'],[/"(?:\\.|[^"\\])*"/,'string'],
  [/-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?/,'number'],[/true|false|null/,'keyword'],[/\/\/.*$/,'comment']
]}})
const aliases={kt:'kotlin',kts:'kotlin',mdown:'markdown',zsh:'shell',bash:'shell',toml:'ini',mm:'objective-c'}
function language(name) {
  const ext=name.split('.').pop().toLowerCase()
  return aliases[ext] || L.getLanguages().find(l=>l.extensions?.includes('.'+ext)||l.filenames?.includes(name))?.id || 'plaintext'
}
const tabs=new Map(), slots=new Map()
const post=(id, data)=>window.webkit.messageHandlers.code.postMessage({id,...data})
function create(tab) {
  const model=M.createModel(tab.text,language(tab.name))
  const record={model,ext:tab.name.split('.').pop().toLowerCase(),offset:tab.offset,y:tab.y}
  tabs.set(tab.id,record)
  model.onDidChangeContent(event=>{
    const change=event.changes.at(-1)
    const edited=change ? change.rangeOffset+change.text.length : 0
    post(tab.id,{edited,changes:event.changes.map(c=>[c.rangeOffset,c.rangeLength,c.text])})
  })
  return record
}
function position(slot) {
  const {id,editor}=slot, record=tabs.get(id)
  if(!record||!editor.getModel()) return
  record.offset=record.model.getOffsetAt(editor.getPosition())
  record.y=editor.getScrollTop()
  post(id,{offset:record.offset,y:record.y,line:editor.getPosition().lineNumber})
}
function makeSlot(){
  const element=document.createElement('div')
  element.className='slot'
  document.body.appendChild(element)
  const editor=M.create(element,{model:null, minimap:{enabled:false},scrollBeyondLastLine:false,
    links:false,occurrencesHighlight:'off',stickyScroll:{enabled:false},automaticLayout:false,
    padding:{top:10,bottom:10},unicodeHighlight:{nonBasicASCII:false,ambiguousCharacters:false},
    wordBasedSuggestions:'off',renderLineHighlight:'none',fixedOverflowWidgets:false,
    lineNumbersMinChars:3,scrollbar:{alwaysConsumeMouseWheel:true}})
  const slot={element,editor,epoch:0}
  editor.addAction({id:'nomoo.format',label:formatTitle,
    precondition:'!editorReadonly',keybindingContext:'editorTextFocus',
    contextMenuGroupId:'1_modification',contextMenuOrder:1,run:()=>formatSource(slot)})
  editor.onDidFocusEditorWidget(()=>{if(slot.id)post(slot.id,{focus:focusRevision})})
  let queued=false
  function track(){
    if(queued)return
    queued=true
    requestAnimationFrame(()=>{queued=false;position(slot)})
  }
  editor.onDidChangeCursorPosition(track)
  editor.onDidScrollChange(track)
  const marks=editor.createDecorationsCollection()
  let seq=0, point, mouse
  const clear=()=>{seq++;marks.clear()}
  async function reference(open,external) {
    const {id}=slot, p=point, token=++seq
    if(!p||!id)return
    const line=p.lineNumber, text=editor.getModel().getLineContent(line)
    if(text.length>32768)return clear()
    const range=await post(id,{text,offset:p.column-1,open,external})
    if(open||seq!==token||id!==slot.id)return
    marks.set(range?[{range:new Range(line,range.start+1,line,range.end+1),
      options:{inlineClassName:'nomoo-link'}}]:[])
  }
  function hover() {
    if(!mouse||!slot.id)return
    const next=editor.getTargetAtClientPoint(mouse.x,mouse.y)?.position
    if(!next){point=null;clear();return}
    if(point && next.column===point.column && next.lineNumber===point.lineNumber && marks.length)return
    point=next
    reference(false,false)
  }
  element.addEventListener('mousemove',event=>{
    mouse={x:event.clientX,y:event.clientY}
    if(event.metaKey)hover()
    else if(point){point=null;clear()}
  },true)
  element.addEventListener('mouseleave',()=>{mouse=null;point=null;clear()})
  element.addEventListener('mousedown',event=>{
    if(!event.metaKey||event.button!==0)return
    const target=editor.getTargetAtClientPoint(event.clientX,event.clientY)
    if(!target?.position)return
    point=target.position
    event.preventDefault()
    event.stopImmediatePropagation()
    reference(true,event.shiftKey)
  },true)
  slot.modifier=down=>down?hover():clear()
  slot.clear=()=>{mouse=null;point=null;clear()}
  return slot
}
window.addEventListener('keydown',e=>{if(e.key==='Meta'&&!e.repeat)for(const s of slots.values())s.modifier(true)})
window.addEventListener('keyup',e=>{if(!e.metaKey)for(const s of slots.values())s.modifier(false)})
window.addEventListener('blur',()=>{for(const s of slots.values())s.modifier(false)})
function detach(slot) {
  position(slot)
  const record=tabs.get(slot.id)
  if(record)record.view=slot.editor.saveViewState()
  slot.clear()
  slot.epoch++
  slot.id=null
  slot.editor.setModel(null)
}
function dispose(slot) {
  detach(slot)
  slot.editor.dispose()
  slot.element.remove()
}
function stroke(text) {
  const keys=text.split('+'), key=keys.pop()
  const names={numpad_add:'NumpadAdd',numpad_subtract:'NumpadSubtract',numpad_divide:'NumpadDivide','-':'Minus','=':'Equal',',':'Comma','.':'Period','/':'Slash',';':'Semicolon',
    "'":'Quote','\\':'Backslash','[':'BracketLeft',']':'BracketRight',up:'UpArrow',down:'DownArrow',
    left:'LeftArrow',right:'RightArrow',pageup:'PageUp',pagedown:'PageDown'}
  const name=names[key] || (/^[a-z]$/.test(key)?'Key'+key.toUpperCase():
    /^\d$/.test(key)?'Digit'+key:key[0].toUpperCase()+key.slice(1))
  if(!KeyCode[name])return 0
  const mods={cmd:KeyMod.CtrlCmd,ctrl:KeyMod.WinCtrl,alt:KeyMod.Alt,shift:KeyMod.Shift}
  return keys.reduce((n,k)=>n|mods[k],KeyCode[name])
}
// The workbench toggle is absent in standalone Monaco. Scope it to the document.
M.registerCommand('editor.action.toggleColumnSelection',()=>{
  for(const slot of slots.values()){
    const {editor,id}=slot
    if(!editor.hasTextFocus())continue
    const record=tabs.get(id)
    slot.key=null
    record.columnSelection=!record.columnSelection
    editor.updateOptions({columnSelection:record.columnSelection})
    break
  }
})
// Search on demand. No persistent word-highlighting provider or background scan.
for(const forward of [true,false]){
  M.registerCommand(forward?'nomoo.nextWord':'nomoo.previousWord',()=>{
    const editor=M.getEditors().find(e=>e.hasTextFocus())
    const model=editor?.getModel(), selection=editor?.getSelection()
    if(!model || !selection || !selection.isSingleLine())return
    const pos=selection.getStartPosition()
    const word=model.getWordAtPosition(pos)
    const text=selection.isEmpty()?word?.word:model.getValueInRange(selection)
    if(!text || text.length>512)return
    const start=selection.isEmpty()?{lineNumber:pos.lineNumber,column:forward?word.endColumn:word.startColumn}:
      forward?selection.getEndPosition():pos
    const find=forward?'findNextMatch':'findPreviousMatch'
    const hit=model[find](text,start,false,true,word?.word===text?"\x60~!@#$%^&*()-=+[{]}\\|;:'\",.<>/?":null,false)
    if(hit){
      editor.setSelection(hit.range)
      editor.revealRangeInCenterIfOutsideViewport(hit.range)
    }
  })
}
M.registerCommand('nomoo.formatFocused',()=>{
  for(const slot of slots.values())if(slot.editor.hasTextFocus())return formatSource(slot)
})
let preferences={}, bindings, revision=0, formatTitle='Format Document or Selection'
function configure({settings,keybindings,formatLabel}) {
  if(formatLabel)formatTitle=formatLabel
  const rules=[]
  for(const {key,command,when} of keybindings){
    if(!when&&!command.startsWith('-')&&!command.startsWith('nomoo.')){
      rules.push({keybinding:0,command:'-'+command})
    }
    const codes=key.split(' ').map(stroke)
    if(codes.includes(0))continue
    rules.push({command,keybinding:codes.length===2?KeyMod.chord(...codes):codes[0],
      when:command.startsWith('-')?when||undefined:'editorTextFocus'+(when?' && '+when:'')})
  }
  bindings?.dispose()
  bindings=rules.length?M.addKeybindingRules(rules):null
  preferences=settings
  revision++
}
function applyPreferences(record,options) {
  if(record.revision!==revision) {
    const model=record.model, values={...preferences}
    for(const [k,v] of Object.entries(preferences))
      if(k.startsWith('[')&&k.includes('['+model.getLanguageId()+']'))Object.assign(values,v)
    const local={}
    for(const [key,value] of Object.entries(values)){
      if(!key.startsWith('editor.'))continue
      const [,name,part]=key.split('.')
      if(part)(local[name]??={})[part]=value
      else local[name]=value
    }
    const {tabSize=4,insertSpaces=true,detectIndentation=true,...rest}=local
    if(detectIndentation)model.detectIndentation(insertSpaces,tabSize)
    else model.updateOptions({tabSize,insertSpaces})
    record.columnSelection=false
    record.custom=rest
    record.revision=revision
  }
  // Recycled slots must not inherit another language's overrides.
  const defaults={smoothScrolling:false,scrollBeyondLastLine:false,folding:true,dragAndDrop:true,
    useTabStops:true,comments:{insertSpace:true,ignoreEmptyLines:true},copyWithSyntaxHighlighting:true,
    wordWrapColumn:80,autoClosingBrackets:'languageDefined',autoClosingQuotes:'languageDefined',
    multiCursorModifier:'alt'}
  return {...defaults,...options,...record.custom,columnSelection:record.columnSelection,comments:{...defaults.comments,...record.custom.comments}}
}

globalThis.nomoo = {
  configure,
  format(id){return formatSource(slots.get(id))},
  update(items, focus, revision) {
    const wanted=new Set(items.map(t=>t.id)), free=[]
    for(const [id,slot] of slots) if(!wanted.has(id)){
      slots.delete(id)
      detach(slot)
      free.push(slot)
    }
    for(const t of items) {
      const record=tabs.get(t.id) || create(t)
      let slot=slots.get(t.id)
      const fresh=!slot
      if(fresh){
        slot=free.pop()||makeSlot()
        slots.set(t.id,slot)
      }
      if(slot.editing!==t.editing || slot.external!==t.external)slot.epoch++
      slot.editing=t.editing
      slot.external=t.external
      const {element,editor}=slot
      element.style.cssText='left:'+t.x+'px;top:'+t.top+'px;width:'+t.w+'px;height:'+t.h+'px'
      editor.layout({width:t.w,height:t.h})
      const font=t.size||13
      const options=applyPreferences(record,{fontFamily:(t.family?JSON.stringify(t.family)+', ':'')+'Menlo, monospace',
        fontSize:font,fontLigatures:t.ligatures,fontWeight:t.thick?'500':'normal',
        lineHeight:Math.round(font*1.45*(1+t.height/100)),wordWrap:t.wrap?'on':'off',readOnly:!t.editing})
      const key=JSON.stringify(options)
      if(slot.key!==key){editor.updateOptions(options);slot.key=key}
      if(fresh){
        slot.id=t.id
        editor.setModel(record.model)
        if(record.view)editor.restoreViewState(record.view)
        else {editor.setPosition(record.model.getPositionAt(record.offset));editor.setScrollTop(record.y)}
      }
      if(t.jump!=null){
        const target=record.model.getPositionAt(t.jump)
        editor.setPosition(target)
        editor.revealPositionInCenterIfOutsideViewport(target)
      }else if(t.line>0){
        const line=Math.min(t.line,record.model.getLineCount())
        editor.setSelection(new Range(line,1,line,record.model.getLineMaxColumn(line)))
        editor.revealLineInCenter(line)
      }
      if(fresh||t.line>0||t.jump!=null){editor.render(true);position(slot)}
    }
    for(const s of free){s.editor.dispose();s.element.remove()}
    focusRevision=revision
    slots.get(focus)?.editor.focus()
  },
  remove(id){
    const slot=slots.get(id)
    if(slot){dispose(slot);slots.delete(id)}
    tabs.get(id)?.model.dispose()
    tabs.delete(id)
  },
  flush(id){return tabs.get(id)?.model.getValue() ?? null},
  modifier(down){for(const slot of slots.values())slot.modifier(down)},
  editor(id){return slots.get(id)?.editor},
  find(id){this.editor(id)?.getAction('actions.find')?.run()}
}
