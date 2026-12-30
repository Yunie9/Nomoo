import { Editor, rootCtx, defaultValueCtx, preserveSourceCtx, editorViewCtx, editorViewOptionsCtx } from '@milkdown/kit/core'
import { commonmark } from '@milkdown/kit/preset/commonmark'
import { gfm } from '@milkdown/kit/preset/gfm'
import { history } from '@milkdown/kit/plugin/history'
import { $prose, getMarkdown } from '@milkdown/kit/utils'
import { Plugin, TextSelection } from '@milkdown/kit/prose/state'

const post = data => window.webkit.messageHandlers.nomoo.postMessage(data)
const editor = Editor.make()
let view
const sync = $prose(() => new Plugin({
  filterTransaction: tr => !tr.docChanged || !view || view.editable,
  view: () => ({
    update(current, previous) {
      if (!view) return
      const next = current.state
      if (next.doc !== previous.doc) post({draft: editor.action(getMarkdown()), edited: next.selection.head})
      if (next.selection.head !== previous.selection.head) post({cursor: next.selection.head})
    }
  })
}))

window.start = async (text, editable, y, cursor) => {
  await editor.config(ctx => {
    ctx.set(rootCtx, document.querySelector('main'))
    ctx.set(defaultValueCtx, text)
    ctx.set(preserveSourceCtx, true)
    ctx.set(editorViewOptionsCtx, {editable: () => editable})
  }).use(commonmark).use(gfm).use(history).use(sync).create()
  view = editor.ctx.get(editorViewCtx)
  const doc = view.state.doc
  const pos = doc.resolve(Math.min(cursor, doc.content.size))
  view.dispatch(view.state.tr.setSelection(TextSelection.near(pos)))
  window.scrollTo(0, y)
  addEventListener('scroll', () => post({y: scrollY}), {passive:true})
}
window.setEditing = enabled => {
  view.setProps({editable: () => enabled})
  if (enabled) view.focus()
}
window.flushDraft = () => post({draft: editor.action(getMarkdown()), cursor: view.state.selection.head, y: scrollY})
window.jumpToEdit = cursor => {
  const doc = view.state.doc
  const pos = doc.resolve(Math.min(Math.max(cursor, 0), doc.content.size))
  view.dispatch(view.state.tr.setSelection(TextSelection.near(pos)).scrollIntoView())
  view.focus()
}
window.focusEditor = () => view?.focus()
const headings = () => document.querySelectorAll('.ProseMirror :is(h1,h2,h3,h4,h5,h6)')
window.outline = () => Array.from(headings(), h => ({
  title: h.textContent, level: Number(h.tagName[1]), above: h.getBoundingClientRect().top <= 12
}))
window.jump = index => {
  const el = headings()[index]
  if (!el) return
  view.focus()
  const pos = view.posAtDOM(el, 0)
  view.dispatch(view.state.tr.setSelection(TextSelection.near(view.state.doc.resolve(pos))))
  el.scrollIntoView({block:'start'})
}
addEventListener('focusin', () => post({focus:true}))
addEventListener('mousedown', () => post({focus:true}), true)
// Resolve plain text using the same path rules as Terminal and the native source view.
let pointer
let generation = 0
function hit(event) {
  const anchor = event.target.closest('a')
  if (anchor) {
    const range = document.createRange()
    range.selectNodeContents(anchor)
    return { range, link: anchor.getAttribute('href') }
  }
  const range = document.caretRangeFromPoint(event.clientX, event.clientY)
  const node = range?.startContainer
  if (!node || node.nodeType !== Node.TEXT_NODE || !view?.dom.contains(node)) return
  const offset = Math.max(0, Math.min(range.startOffset, node.length - 1))
  range.setStart(node, offset)
  range.setEnd(node, Math.min(offset + 1, node.length))
  if (range.getBoundingClientRect().left > event.clientX && offset) {
    range.setStart(node, offset - 1)
    range.setEnd(node, offset)
  }
  const box = range.getBoundingClientRect()
  if (event.clientX < box.left || event.clientX > box.right ||
      event.clientY < box.top || event.clientY > box.bottom) return
  return {range, text: node.data, offset: range.startOffset}
}
async function hover(event) {
  const token = ++generation
  CSS.highlights?.delete('reference')
  document.body.style.cursor = ''
  const target = event && hit(event)
  if (!target) return
  const {range, ...query} = target
  const result = await post({resolve:query})
  if (!result || token !== generation || !range.startContainer.isConnected) return
  if (query.text) {
    if (query.text !== range.startContainer.data) return
    range.setStart(range.startContainer, result.start)
    range.setEnd(range.startContainer, result.end)
  }
  if (CSS.highlights) CSS.highlights.set('reference', new Highlight(range))
  document.body.style.cursor = 'pointer'
}
addEventListener('mousemove', e => { pointer = e; if (e.metaKey) hover(e) })
addEventListener('keydown', e => { if (e.key === 'Meta') hover(pointer) })
addEventListener('keyup', e => { if (!e.metaKey) hover() })
addEventListener('blur', () => hover())
document.addEventListener('mouseleave', () => { pointer = null; hover() })
addEventListener('click', event => {
  if (event.target.closest('a')) event.preventDefault()
  if (!event.isTrusted || !event.metaKey) return
  const target = hit(event)
  if (!target) return
  event.preventDefault()
  const {range, ...query} = target
  post({resolve: query, open: true, external: event.shiftKey})
}, true)
addEventListener('drop', event => event.preventDefault())
