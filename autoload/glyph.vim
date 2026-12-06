let s:bundled_binary = 'glyph'

function! glyph#notify(method, args) abort
  if !get(s:, 'registered', v:false)
    let binary = exepath(expand(get(g:, 'glyph_binary', s:bundled_binary), 1))
    if empty(binary)
      throw 'glyph: Go executable not found'
    endif
    call goda#register('glyph', binary, {'version': 1})
    let s:registered = v:true
  endif
  return call('goda#notify', ['glyph', a:method] + a:args)
endfunction

function! glyph#event(id, ok, value) abort
  call luaeval("require('glyph.backend').event(_A[1], _A[2], _A[3])", [a:id, a:ok, a:value])
endfunction
