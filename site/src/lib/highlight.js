const KW = new Set([
  'var', 'while', 'for', 'if', 'else', 'break', 'continue', 'print',
  'emit', 'patch', 'jump', 'goto', 'cell', 'len', 'sys', 'return',
])

const BUILTIN = new Set([
  'sumv', 'dotv', 'minv', 'maxv', 'addv', 'mulv', 'saxpy', 'scalev', 'maddv',
  'fsumv', 'fdotv', 'faddv', 'fmulv', 'fsaxpy', 'fscalev', 'fmaddv', 'gsumv',
  'u8', 'w', 'bit',
])

// 极简 vylog 高亮：注释 / 字符串 / 数字 / 关键字 / 内建 / 标签
export function highlight(src) {
  const out = []
  let i = 0
  const push = (cls, txt) => out.push(cls ? `<span class="${cls}">${txt}</span>` : txt)

  while (i < src.length) {
    const c = src[i]

    // 注释到行尾
    if (c === ';') {
      let j = src.indexOf('\n', i)
      if (j === -1) j = src.length
      push('text-zinc-500 italic', esc(src.slice(i, j)))
      i = j
      continue
    }

    // 标签 @name:
    if (c === '@') {
      let j = i + 1
      while (j < src.length && /[\w]/.test(src[j])) j++
      push('text-amber-300', esc(src.slice(i, j)))
      i = j
      continue
    }

    // 数字
    if (/[0-9]/.test(c)) {
      let j = i
      while (j < src.length && /[0-9]/.test(src[j])) j++
      push('text-orange-300', esc(src.slice(i, j)))
      i = j
      continue
    }

    // 标识符
    if (/[A-Za-z_]/.test(c)) {
      let j = i
      while (j < src.length && /[\w]/.test(src[j])) j++
      const w = src.slice(i, j)
      if (KW.has(w)) push('text-emerald-300 font-medium', esc(w))
      else if (BUILTIN.has(w)) push('text-sky-300', esc(w))
      else push(null, esc(w))
      i = j
      continue
    }

    push(null, esc(c))
    i++
  }
  return out.join('')
}

function esc(s) {
  return s
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
}
