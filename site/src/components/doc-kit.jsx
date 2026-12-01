import { highlight } from '@/lib/highlight'

export function Code({ children, title }) {
  const src = String(children).replace(/^\n/, '').replace(/\n$/, '')
  return (
    <div className="rounded-lg border border-border bg-[#0a0a0c] overflow-hidden">
      {title && (
        <div className="px-4 py-2 border-b border-border text-xs text-muted-foreground font-mono">
          {title}
        </div>
      )}
      <pre className="code-block p-4 overflow-x-auto text-[#d4d4d8]">
        <code dangerouslySetInnerHTML={{ __html: highlight(src) }} />
      </pre>
    </div>
  )
}

export function Output({ children }) {
  const src = String(children).replace(/^\n/, '').replace(/\n$/, '')
  return (
    <div className="rounded-lg border border-emerald-500/25 bg-emerald-500/[0.04] overflow-hidden">
      <div className="px-4 py-1.5 border-b border-emerald-500/20 text-[11px] text-emerald-400/80 font-mono">
        实测输出
      </div>
      <pre className="p-4 overflow-x-auto text-[13px] text-emerald-200/90 font-mono leading-relaxed">
        {src}
      </pre>
    </div>
  )
}

export function Note({ children, kind = 'note' }) {
  const tone =
    kind === 'warn'
      ? 'border-amber-500/30 bg-amber-500/[0.06] text-amber-200/90'
      : kind === 'bad'
      ? 'border-rose-500/30 bg-rose-500/[0.06] text-rose-200/90'
      : 'border-sky-500/30 bg-sky-500/[0.06] text-sky-200/90'
  const label =
    kind === 'warn' ? '注意' : kind === 'bad' ? '不支持' : '说明'
  return (
    <div className={`rounded-lg border ${tone} px-4 py-3 text-sm leading-relaxed`}>
      <span className="font-mono text-[11px] uppercase tracking-wider opacity-70 mr-2">
        {label}
      </span>
      {children}
    </div>
  )
}

export function Section({ id, title, subtitle, children }) {
  return (
    <section id={id} className="max-w-6xl mx-auto px-6 py-20 md:py-24">
      <div className="mb-12">
        <h2 className="text-3xl md:text-4xl font-bold tracking-tight">{title}</h2>
        {subtitle && <p className="mt-3 text-lg text-muted-foreground">{subtitle}</p>}
      </div>
      {children}
    </section>
  )
}

export function Stat({ value, unit, label }) {
  return (
    <div className="rounded-lg border border-border bg-card p-6">
      <div className="flex items-baseline gap-2">
        <span className="text-3xl font-bold tracking-tight text-primary">{value}</span>
        <span className="text-xs text-muted-foreground font-mono">{unit}</span>
      </div>
      <div className="text-xs text-muted-foreground mt-2">{label}</div>
    </div>
  )
}

export function H2({ children }) {
  return <h2 className="text-2xl md:text-3xl font-bold tracking-tight mt-14 mb-5">{children}</h2>
}

export function H3({ children }) {
  return <h3 className="text-lg font-semibold mt-9 mb-3">{children}</h3>
}

export function P({ children }) {
  return <p className="text-muted-foreground leading-relaxed my-4">{children}</p>
}

function inlineMd(s) {
  return s
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/\*\*([^*]+)\*\*/g, '<strong class="text-foreground font-semibold">$1</strong>')
    .replace(/`([^`]+)`/g, '<code class="font-mono text-[12px] text-foreground">$1</code>')
}

export function Table({ head, rows }) {
  return (
    <div className="rounded-lg border border-border overflow-hidden my-6">
      <table className="w-full text-sm">
        <thead>
          <tr className="bg-card border-b border-border">
            {head.map((h) => (
              <th
                key={h}
                className="px-4 py-2.5 text-left font-medium text-muted-foreground text-xs"
              >
                {h}
              </th>
            ))}
          </tr>
        </thead>
        <tbody className="divide-y divide-border">
          {rows.map((r, i) => (
            <tr key={i}>
              {r.map((c, j) => (
                <td
                  key={j}
                  className={`px-4 py-2.5 align-top ${j === 0 ? 'font-mono text-[13px]' : 'text-muted-foreground'}`}
                  dangerouslySetInnerHTML={{ __html: inlineMd(String(c)) }}
                />
              ))}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  )
}
