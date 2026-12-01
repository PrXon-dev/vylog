import { Button } from '@/components/ui/button'
import { Card, CardContent, CardHeader, CardTitle } from '@/components/ui/card'
import { Badge } from '@/components/ui/badge'
import { Separator } from '@/components/ui/separator'

function Code({ children, title }) {
  return (
    <div className="rounded-lg border border-border bg-[#0a0a0c] overflow-hidden">
      {title && (
        <div className="px-4 py-2 border-b border-border text-xs text-muted-foreground font-mono">
          {title}
        </div>
      )}
      <pre className="code-block p-4 overflow-x-auto text-[#d4d4d8]">{children}</pre>
    </div>
  )
}

const NAV = [
  ['为什么', '#why'],
  ['模型', '#model'],
  ['写代码', '#code'],
  ['性能', '#perf'],
  ['库', '#lib'],
  ['开始', '#start'],
]

export default function App() {
  return (
    <div className="min-h-screen">
      {/* ---------- 导航 ---------- */}
      <header className="sticky top-0 z-50 border-b border-border bg-background/80 backdrop-blur-xl">
        <div className="max-w-6xl mx-auto px-6 h-16 flex items-center justify-between">
          <div className="flex items-center gap-3">
            <div className="w-8 h-8 rounded bg-primary/15 border border-primary/40 flex items-center justify-center">
              <span className="text-primary font-mono font-bold text-sm">V</span>
            </div>
            <span className="font-semibold tracking-tight">Vylog&nbsp;64</span>
            <Badge variant="outline" className="text-[10px] font-mono">v0.1</Badge>
          </div>
          <nav className="hidden md:flex items-center gap-6">
            {NAV.map(([label, href]) => (
              <a
                key={href}
                href={href}
                className="text-sm text-muted-foreground hover:text-foreground transition-colors"
              >
                {label}
              </a>
            ))}
            <Button size="sm" asChild>
              <a href="#start">下载</a>
            </Button>
          </nav>
        </div>
      </header>

      {/* ---------- Hero ---------- */}
      <section className="relative overflow-hidden">
        <div className="absolute inset-0 grid-bg opacity-40" />
        <div className="absolute inset-0 bg-gradient-to-b from-transparent via-transparent to-background" />
        <div className="relative max-w-6xl mx-auto px-6 py-28 md:py-36">
          <Badge variant="outline" className="mb-6 font-mono text-xs">
            Windows x64 · FASM · 零依赖
          </Badge>
          <h1 className="text-5xl md:text-7xl font-extrabold tracking-tight leading-[1.05] max-w-4xl">
            把<span className="text-primary glow">主循环</span>
            <br />
            交到你手里
          </h1>
          <p className="mt-8 text-lg md:text-xl text-muted-foreground max-w-2xl leading-relaxed">
            别的语言想方设法把翻译过程藏起来。
            Vylog 把它<span className="text-foreground font-medium">摊开</span>给你看，
            然后交给你改。程序是一张格子表，主循环是一条能写的工作表。
          </p>
          <div className="mt-10 flex flex-wrap gap-3">
            <Button size="lg" asChild>
              <a href="#start">开始使用</a>
            </Button>
            <Button size="lg" variant="outline" asChild>
              <a href="#model">看它怎么工作</a>
            </Button>
          </div>

          {/* 一格 */}
          <div className="mt-16 max-w-3xl">
            <div className="text-xs text-muted-foreground font-mono mb-3">一格 = 64 字节</div>
            <div className="flex flex-wrap gap-px rounded-lg overflow-hidden border border-border">
              {[
                ['op', '8'],
                ['A', '8'],
                ['B', '8'],
                ['next', '8'],
                ['ver', '8'],
                ['true', '8'],
                ['false', '8'],
                ['aux', '8'],
              ].map(([name, w], i) => (
                <div
                  key={name}
                  className={`flex-1 min-w-[72px] px-3 py-4 text-center ${
                    i === 0
                      ? 'bg-primary/15'
                      : i === 3
                      ? 'bg-primary/10'
                      : 'bg-card'
                  }`}
                >
                  <div className="font-mono text-sm font-semibold">{name}</div>
                  <div className="text-[10px] text-muted-foreground mt-1">{w}B</div>
                </div>
              ))}
            </div>
          </div>
        </div>
      </section>

      {/* ---------- 为什么 ---------- */}
      <Section id="why" title="为什么要有这门语言" subtitle="三件别的语言做不到的事">
        <div className="grid md:grid-cols-3 gap-5">
          <Feature
            n="01"
            title="位置是格号，不是地址"
            body="保存一个 (格号, 版本) 就能冻结整个程序状态。断点续传、时间旅行、进程迁移——都是同一条指令。"
          />
          <Feature
            n="02"
            title="表是可写的"
            body="程序运行期能 emit 新格子、patch 改旧格子。编译器不锁死任何东西，热路径可以就地变形状。"
          />
          <Feature
            n="03"
            title="没有函数、没有栈、没有对象"
            body="「函数」是一段格子加一条槽号约定。参数和返回地址全在寄存器里，一次内存往返都没有。"
          />
        </div>

        <div className="mt-10 rounded-lg border border-border bg-card p-6 md:p-8">
          <p className="text-muted-foreground leading-relaxed">
            解释器和编译器都要做一件事：把源码翻译成机器能动的东西，然后不停地查表分发。
            <span className="text-foreground">Vylog 把这张表直接给你。</span>
            你不必接受它的分发策略——你可以换掉、合并、或者整个跳过。
          </p>
        </div>
      </Section>

      <Separator />

      {/* ---------- 模型 ---------- */}
      <Section id="model" title="它怎么跑" subtitle="一条直接跳转，不是分支预测">
        <div className="grid md:grid-cols-2 gap-8 items-start">
          <div className="space-y-6">
            <p className="text-muted-foreground leading-relaxed">
              主循环只做三件事：取 <code className="text-primary font-mono text-sm">op</code>、
              执行、跳到 <code className="text-primary font-mono text-sm">next</code>。
            </p>
            <p className="text-muted-foreground leading-relaxed">
              <code className="text-primary font-mono text-sm">next</code> 是编译器预先填好的，
              所以「顺序执行」是一次直接跳转——没有比较链，没有间接分派。
              热区还能整段编译成原生码。
            </p>
            <div className="space-y-3 pt-2">
              {[
                ['顺', '一格接一格，直接跳转'],
                ['转', '条件跳转目标存在 true/false 字段'],
                ['返', 'jmpi 从寄存器取格号跳回'],
                ['改', 'emit / patch 在运行期改表'],
              ].map(([k, v]) => (
                <div key={k} className="flex gap-3 items-start">
                  <span className="w-7 h-7 shrink-0 rounded bg-primary/15 border border-primary/30 flex items-center justify-center font-mono text-xs text-primary">
                    {k}
                  </span>
                  <span className="text-sm text-muted-foreground pt-1">{v}</span>
                </div>
              ))}
            </div>
          </div>
          <Code title="主循环的心脏">
{`v_dispatch:
    movzx eax, byte [rsi]      ; 取 op
    lea   rcx, [op_table]
    jmp   [rcx + rax*8]        ; 尾调用，无 call/ret

op_add:
    add   rax, [rsi+8]
    lea   rsi, [rsi+64]        ; 下一格
    jmp   v_dispatch           ; 回来

; 这就是全部。没有递归下降，
; 没有 AST 遍历，没有解释器循环。`}
          </Code>
        </div>
      </Section>

      <Separator />

      {/* ---------- 写代码 ---------- */}
      <Section id="code" title="怎么写东西" subtitle="像 JS 和 Go 的混合体，但只有整数">
        <div className="grid md:grid-cols-2 gap-6">
          <Code title="基础：变量 / 循环 / 数组">
{`var xs = [10, 20, 30]
print len(xs), xs[1]        ; 3 20

var s = 0
var i = 0
while i < len(xs) {
  s = s + xs[i]
  i = i + 1
}
print s                     ; 60`}
          </Code>

          <Code title="库：一段格子 + 一条 ABI">
{`; ABI：槽3 = 返回格号，槽4 = a/结果，槽5 = b
var s0 = 0                  ; 占位，把下面挤到槽 3
var s1 = 0
var s2 = 0
var ra = 0                  ; 槽 3
var a  = 0                  ; 槽 4
var b  = 0                  ; 槽 5
var L  = 0
var g1 = 0
var g3 = 0
var g5 = 0
var ex = 0

L  = emit(lt, 4, 5)         ; a < b ?
g1 = emit(lt, 5, 4)         ; b < a ?
g3 = emit(sub, 5, 4)        ; b -= a
     emit(jmp, 0, 0)
g5 = emit(sub, 4, 5)        ; a -= b
     emit(jmp, 0, 0)
ex = emit(jmpi, 3, 0)       ; 按槽 3 跳回

patch L,  5, g3             ; 真分支
patch L,  6, g1
patch g1, 5, g5
patch g1, 6, ex
patch L+3, 3, L             ; 两条回边
patch L+5, 3, L

ra = cell(@after)           ; 返回地址 = 格号
a = 48
b = 18
jump L
@after:
print a                     ; 6`}
          </Code>
        </div>

        <div className="mt-6 rounded-lg border border-border bg-card p-6">
          <h4 className="font-semibold mb-4">四条性能纪律</h4>
          <div className="grid md:grid-cols-2 gap-x-8 gap-y-3 text-sm">
            {[
              ['标量 ≤ 6 个', '前 6 个住寄存器，第 7 个起慢 2.3 倍'],
              ['不变量提到循环外', '循环体内不重复计算'],
              ['一格一动作', 'x = x + a*b 折叠成一条 madd'],
              ['数组先取到标量', '别让 arr[i] 参与每次运算'],
            ].map(([t, d]) => (
              <div key={t} className="flex gap-3">
                <span className="text-primary mt-0.5">▸</span>
                <div>
                  <div className="font-medium">{t}</div>
                  <div className="text-muted-foreground text-xs mt-0.5">{d}</div>
                </div>
              </div>
            ))}
          </div>
        </div>
      </Section>

      <Separator />

      {/* ---------- 性能 ---------- */}
      <Section id="perf" title="跑得怎么样" subtitle="仓库里有可复现的基准，数字来自实测">
        <div className="grid md:grid-cols-4 gap-5">
          <Stat value="0.98×" unit="vs C" label="数组遍历（memory-bound）" />
          <Stat value="1.31×" unit="vs C" label="归约求和" />
          <Stat value="1.51×" unit="vs C" label="计算核心循环" />
          <Stat value="1.89×" unit="vs C" label="真实业务分支" />
        </div>
        <p className="mt-8 text-sm text-muted-foreground max-w-3xl leading-relaxed">
          上表是 C 的倍数（越小越接近）。数组遍历已经打平 —— 那一段是内存墙，
          指令差距被延迟吃掉。纯计算段还差 1.3~1.9 倍，差距在每格的分派与记账开销。
        </p>

        <div className="mt-8 rounded-lg border border-border overflow-hidden">
          <div className="px-5 py-3 border-b border-border bg-card text-sm font-medium">
            与其它语言对比（四用例几何平均，相对 Vylog 的速度倍数，越高越快）
          </div>
          <div className="divide-y divide-border">
            {[
              ['Go', 1.31, '比我们快 1.31×'],
              ['Rust', 1.25, '比我们快 1.25×'],
              ['Vylog (JIT)', 1.0, '基准'],
              ['LuaJIT', 0.35, '均值慢 2.9×；但 biz 上快我们 11×'],
              ['Node (V8)', 0.02, '慢约 50×'],
              ['CPython 3.12', 0.009, '慢约 110×'],
            ].map(([name, v, note]) => (
              <div key={name} className="px-5 py-3 flex items-center gap-4">
                <div className="w-32 shrink-0 text-sm font-mono">{name}</div>
                <div className="flex-1 h-1.5 rounded-full bg-muted overflow-hidden">
                  <div
                    className="h-full bg-primary rounded-full"
                    style={{ width: `${Math.max((v / 1.31) * 100, 2)}%` }}
                  />
                </div>
                <div className="w-44 shrink-0 text-xs text-muted-foreground text-right">
                  {note}
                </div>
              </div>
            ))}
          </div>
        </div>

        <p className="mt-6 text-sm text-muted-foreground max-w-3xl leading-relaxed">
          热区会被整段编译成原生 x86-64。冷区留在解释器里，
          <span className="text-foreground">在热之前不付编译成本</span>。
          AOT 模式下启动成本从 ~16 ms 降到 ~1 ms。
        </p>
      </Section>

      <Separator />

      {/* ---------- 库 ---------- */}
      <Section id="lib" title="没有对象，怎么写正经程序" subtitle="平行数组 + 下标当句柄">
        <div className="grid md:grid-cols-2 gap-8">
          <div>
            <p className="text-muted-foreground leading-relaxed mb-6">
              对象布局是「一个元素带全部字段」，遍历一个字段会把不用的字段一起拉进缓存。
              平行数组是「所有元素的同一字段连续」——遍历哪个字段就只碰哪个数组。
            </p>
            <p className="text-sm text-muted-foreground leading-relaxed">
              这是 C 以前和 Fortran 的标准做法，也是游戏引擎里 ECS 的形态。
              <span className="text-foreground">CPU 预取器对这两种形状的表现差一个量级。</span>
            </p>
          </div>
          <Code title="对象 = 平行数组 + 下标句柄">
{`var id   = u8[1000]     ; 字段 1
var age  = u8[1000]     ; 字段 2
var name = [1000]       ; 字段 3

id[0]=7  age[0]=31  name[0]=101
id[1]=8  age[1]=45  name[1]=102

; 遍历 age 列：只碰这一个数组
var total = 0
var i = 0
while i < 2 {
  total = total + age[i]
  i = i + 1
}
print total             ; 76`}
          </Code>
        </div>
      </Section>

      <Separator />

      {/* ---------- 开始 ---------- */}
      <Section id="start" title="开始" subtitle="一个 exe，零依赖">
        <div className="grid md:grid-cols-2 gap-6">
          <Card>
            <CardHeader>
              <CardTitle className="text-base">解释执行</CardTitle>
            </CardHeader>
            <CardContent>
              <Code>vylog.exe hello.vy</Code>
              <p className="text-xs text-muted-foreground mt-4 leading-relaxed">
                直接跑，热区自动 JIT。适合开发和交互。
              </p>
            </CardContent>
          </Card>
          <Card>
            <CardHeader>
              <CardTitle className="text-base">编译成独立 exe</CardTitle>
            </CardHeader>
            <CardContent>
              <Code>vylog.exe hello.vy -aot=hello.exe</Code>
              <p className="text-xs text-muted-foreground mt-4 leading-relaxed">
                产出 PE64，不依赖运行时。启动 ~1 ms。
              </p>
            </CardContent>
          </Card>
        </div>

        <div className="mt-8 rounded-lg border border-primary/30 bg-primary/5 p-6 md:p-8">
          <h3 className="font-semibold mb-3">仓库里有什么</h3>
          <div className="grid md:grid-cols-2 gap-x-8 gap-y-2 text-sm font-mono text-muted-foreground">
            <div><span className="text-primary">sdk/bin/</span>vylog.exe</div>
            <div><span className="text-primary">sdk/</span>AGENTS.md — 语言说明书</div>
            <div><span className="text-primary">sdk/examples/</span>06 个可跑例子</div>
            <div><span className="text-primary">src/</span>FASM 运行时源码</div>
            <div><span className="text-primary">site/</span>这个网站</div>
            <div><span className="text-primary">bench_*/</span>基准测试套件</div>
          </div>
        </div>
      </Section>

      {/* ---------- 页脚 ---------- */}
      <footer className="border-t border-border mt-20">
        <div className="max-w-6xl mx-auto px-6 py-12">
          <div className="flex flex-col md:flex-row justify-between gap-8">
            <div>
              <div className="flex items-center gap-3 mb-3">
                <div className="w-7 h-7 rounded bg-primary/15 border border-primary/40 flex items-center justify-center">
                  <span className="text-primary font-mono font-bold text-xs">V</span>
                </div>
                <span className="font-semibold">Vylog 64</span>
              </div>
              <p className="text-sm text-muted-foreground max-w-xs leading-relaxed">
                一门让你直接改写主循环的语言。
              </p>
            </div>
            <div className="flex gap-12 text-sm">
              <div className="space-y-2">
                <div className="font-medium mb-3">文档</div>
                <a href="#model" className="block text-muted-foreground hover:text-foreground">语言模型</a>
                <a href="#code" className="block text-muted-foreground hover:text-foreground">语法</a>
                <a href="#lib" className="block text-muted-foreground hover:text-foreground">库与 ABI</a>
              </div>
              <div className="space-y-2">
                <div className="font-medium mb-3">项目</div>
                <a href="#start" className="block text-muted-foreground hover:text-foreground">下载</a>
                <a href="#perf" className="block text-muted-foreground hover:text-foreground">性能</a>
                <a href="https://github.com" className="block text-muted-foreground hover:text-foreground">GitHub</a>
              </div>
            </div>
          </div>
          <div className="mt-10 pt-6 border-t border-border text-xs text-muted-foreground font-mono">
            MIT License · Built with FASM · Windows x64
          </div>
        </div>
      </footer>
    </div>
  )
}

function Section({ id, title, subtitle, children }) {
  return (
    <section id={id} className="max-w-6xl mx-auto px-6 py-20 md:py-24">
      <div className="mb-12">
        <h2 className="text-3xl md:text-4xl font-bold tracking-tight">{title}</h2>
        {subtitle && (
          <p className="mt-3 text-lg text-muted-foreground">{subtitle}</p>
        )}
      </div>
      {children}
    </section>
  )
}

function Feature({ n, title, body }) {
  return (
    <div className="rounded-lg border border-border bg-card p-6 hover:border-primary/40 transition-colors">
      <div className="font-mono text-xs text-primary mb-4">{n}</div>
      <h3 className="font-semibold mb-3">{title}</h3>
      <p className="text-sm text-muted-foreground leading-relaxed">{body}</p>
    </div>
  )
}

function Stat({ value, unit, label }) {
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
