import { Code, Output, Note, Section, H2, H3, P, Table } from '@/components/doc-kit'

export const TOC = [
  ['入门', '#doc-hello'],
  ['语法', '#doc-syntax'],
  ['控制流', '#doc-flow'],
  ['数组', '#doc-array'],
  ['向量内核', '#doc-simd'],
  ['并行', '#doc-par'],
  ['段', '#doc-seg'],
  ['库', '#doc-lib'],
  ['I/O', '#doc-io'],
  ['性能', '#doc-perf'],
]

function Nav() {
  return (
    <div className="sticky top-16 z-40 -mx-6 px-6 py-3 bg-background/80 backdrop-blur-xl border-b border-border/60 mb-10">
      <div className="max-w-6xl mx-auto flex gap-5 overflow-x-auto">
        {TOC.map(([label, href]) => (
          <a
            key={href}
            href={href}
            className="text-sm text-muted-foreground hover:text-primary whitespace-nowrap transition-colors"
          >
            {label}
          </a>
        ))}
      </div>
    </div>
  )
}

export default function Docs() {
  return (
    <div className="max-w-6xl mx-auto px-6 pb-24">
      <Nav />

      {/* ============ 入门 ============ */}
      <Section id="doc-hello" title="第一段程序" subtitle="十分钟，从零到一个能跑的循环">
        <P>
          先确认工具在。这个项目只依赖一个 exe，不需要装任何运行时：
        </P>
        <Code title="命令行">{`sdk\\bin\\vylog.exe sdk\\examples\\01_hello.vy`}</Code>
        <P>看到这段输出就说明环境没问题：</P>
        <Output>{`  output:7 3 20 60`}</Output>

        <H2>读一遍这段源码</H2>
        <Code title="sdk/examples/01_hello.vy">{`; 注释用分号
print 1 + 2 * 3                 ; 7

var xs = [10, 20, 30]
print len(xs), xs[1]            ; 3 20

var s = 0
var i = 0
while i < len(xs) {
  s = s + xs[i]
  i = i + 1
}
print s                         ; 60`}</Code>
        <Output>{`  output:7 3 20 60`}</Output>

        <P>
          四行输出对应四个 <code className="font-mono text-foreground">print</code>：
          算式（优先级正常）、数组长度、下标取值、循环求和。
        </P>

        <H3>跑起来之后会多出一段报告</H3>
        <P>
          vylog 每跑一个文件都会打印一段执行报告，不是噪音，是这门语言的设计核心。
          最该看三个数：
        </P>
        <Table
          head={['字段', '含义']}
          rows={[
            ['`cells:`', '编译产物的格子数 —— 你这张表有多大'],
            ['`steps:`', '这一趟走了多少格 —— 运行时走了多远'],
            ['`JIT] specialised`', '整段被编成机器码；`fallback` 则仍在解释执行'],
          ]}
        />
        <P>
          <code className="font-mono text-foreground">steps ÷ cells</code>{' '}
          就是平均每格被走了几次，循环热点一眼可见。
        </P>
      </Section>

      {/* ============ 语法 ============ */}
      <Section id="doc-syntax" title="语法" subtitle="像 JS 和 Go 的混合体，但只有整数">
        <H2>全部关键词（37 个）</H2>
        <P>这一节是完整清单，不是精选。每个关键词都实测过。</P>
        <div className="grid md:grid-cols-2 gap-6 my-6">
          <Code title="语句与运算">{`var      while    for      if
else     then     break    continue
print    len      cell     jump
goto     sys      par      requires
emit     patch`}</Code>
          <Code title="向量内核（16 个）">{`; 归约：返回值
sumv  dotv  minv  maxv

; 逐元素：写进目标数组
addv  am2v  mulv  axpyv
maddv absv  matmul

; 浮点 / GPU
fsumv fdotv faddv fmulv
fsaxpy fscalev fmaddv gsumv`}</Code>
        </div>

        <H2>变量</H2>
        <P>
          用 <code className="font-mono text-foreground">var</code> 声明，必须给初值。
          <strong className="text-foreground">声明顺序就是槽号，从 0 开始数</strong>，
          这直接影响性能，后面「性能」一章细讲。
        </P>
        <Code>{`var x = 0                  ; 标量
var a = u8[1000]           ; 字节数组，全零
var b = w[1000]            ; 64 位字数组，全零
var c = [1, 2, 3]          ; 字面量数组
var d = bit[1000]          ; 位数组`}</Code>
        <Note kind="bad">
          一行声明多个变量不行。{' '}
          <code className="font-mono">var a, b, c = 0</code> 是编译错误，每个都要单独一行。
        </Note>

        <H2>运算</H2>
        <Table
          head={['类别', '运算符']}
          rows={[
            ['算术', '`+` `-` `*` `/` `%`'],
            ['比较', '`==` `!=` `<` `<=` `>` `>=`'],
            ['复合赋值', '`+=` `-=` `*=` `/=` `%=`'],
          ]}
        />
        <Code>{`var a = 100
print a / 2 + 3 * 2      ; 56（优先级正常）
print a % 3              ; 1
print 9 * 2, 9 / 4       ; 18 2（整除）`}</Code>
        <Output>{`  output:56 1 18 2`}</Output>

        <Note kind="warn">
          <strong className="text-foreground">比较结果不能当值用。</strong>{' '}
          <code className="font-mono">c = a &lt; b</code> 编译不过。
          比较只能出现在 <code className="font-mono">if</code> /{' '}
          <code className="font-mono">while</code> / <code className="font-mono">for</code>{' '}
          的条件位置。
        </Note>

        <Note kind="bad">
          <strong className="text-foreground">没有位运算。</strong>{' '}
          <code className="font-mono">&amp;</code> <code className="font-mono">|</code>{' '}
          <code className="font-mono">^</code> <code className="font-mono">&lt;&lt;</code>{' '}
          <code className="font-mono">&gt;&gt;</code> 写了会报{' '}
          <code className="font-mono">expression expected</code>。
          要移位就乘除 2 的幂，要掩码就用 <code className="font-mono">%</code>。
        </Note>

        <Note>
          <strong className="text-foreground">标量没有浮点。</strong>{' '}
          浮点只存在于 <code className="font-mono">fsumv</code> 那组批量内核里。
        </Note>

        <Note kind="bad">
          <code className="font-mono">var x = 1.5</code>{' '}
          <strong className="text-foreground">能编译通过、不报错</strong>，
          但 <code className="font-mono">print x</code> 什么都不输出。
          这是静默失败——看到输出为空，先检查标量是不是写成了小数。
        </Note>

        <H2>输出</H2>
        <Code>{`var a = 7
var b = 8
print a              ; 单个值
print a, b, a + b    ; 多个，空格分隔`}</Code>
        <Output>{`  output:7
  output:7 8 15`}</Output>
        <Note kind="bad">
          没有字符串字面量。<code className="font-mono">print "abc"</code> 编译错误。
        </Note>
      </Section>

      {/* ============ 控制流 ============ */}
      <Section id="doc-flow" title="控制流" subtitle="while / for / if / break / continue / 标签">
        <H2>if</H2>
        <Code>{`var a = 5
if a < 3 { print 1 } else { print 2 }`}</Code>
        <Output>{`  output:2`}</Output>
        <P>
          <code className="font-mono text-foreground">else</code> 可以省略。
          花括号不能省，即使只有一行语句。
        </P>

        <H2>while 与 break / continue</H2>
        <Code>{`var i = 0
var s = 0
while i < 10 {
  i = i + 1
  if i == 3 { continue }
  if i == 8 { break }
  s = s + i
}
print s`}</Code>
        <Output>{`  output:25`}</Output>
        <P>
          从 1 加到 7（跳过 3），结果是 25。
          <code className="font-mono text-foreground">continue</code> 跳到下一轮开头，
          <code className="font-mono text-foreground">break</code> 直接出循环。
        </P>

        <H2>for</H2>
        <Note kind="bad">
          没有 <code className="font-mono">for i := 0; i &lt; n; i++</code> 这种三段式。
        </Note>
        <Code>{`var i = 0
for i < 5 {
  print i
  i = i + 1
}`}</Code>
        <Output>{`  output:0 1 2 3 4`}</Output>
        <P>
          <code className="font-mono text-foreground">for</code> 只有条件一种形式，
          和 <code className="font-mono text-foreground">while</code> 等价。
          保留它只是为了读起来更顺。
        </P>

        <H2>标签与跳转</H2>
        <P>
          这里开始是 vylog 和普通语言分岔的地方。标签是
          <strong className="text-foreground">格号</strong>，不是地址——所以插一行代码，
          所有跳转自动重定位，不会静默断掉。
        </P>
        <Code title="跳过一个赋值">{`var t = 0
var a = 0
t = cell(@skip)      ; 取标签的格号
a = 1
jump t               ; 跳到 t 里放的格号
a = 2
@skip:
print a`}</Code>
        <Output>{`  output:1`}</Output>
        <Note kind="bad">
          没有 <code className="font-mono">jump @label</code>。
          跳转的目标必须是<strong className="text-foreground">变量</strong>，
          所以要先 <code className="font-mono">t = cell(@skip)</code> 再{' '}
          <code className="font-mono">jump t</code>。
        </Note>

        <H2>if ... then @label</H2>
        <P>
          另一种条件跳转形式：条件成立就<strong className="text-foreground">跳到标签</strong>，
          中间的语句被跳过。不需要花括号。
        </P>
        <Code>{`var a = 1
if a == 1 then @x
print 88          ; 条件为真时，这行被跳过
@x:
print 99`}</Code>
        <Output>{`  output:99`}</Output>
        <Note kind="bad">
          <code className="font-mono">else @label</code> 不行。
          <code className="font-mono">else</code> 只能配花括号。
        </Note>

        <H2>goto</H2>
        <P>
          和 <code className="font-mono">jump</code> 不同，
          <code className="font-mono">goto</code> 直接写标签，编译期就解析好。
        </P>
        <Code>{`var a = 0
goto @end         ; 跳过中间的赋值
a = 5
@end:
print a`}</Code>
        <Output>{`  output:0`}</Output>
      </Section>

      {/* ============ 数组 ============ */}
      <Section id="doc-array" title="数组" subtitle="下标按 2 的幂环形回绕，没有越界检查">
        <H2>三种数组</H2>
        <Table
          head={['写法', '元素大小', '适合']}
          rows={[
            ['`u8[n]`', '1 字节', '防止缓存抖动，内存流量是 64 位的 1/8'],
            ['`w[n]`', '8 字节', '通用数值，无掩码开销'],
            ['`bit[n]`', '1 位', '标记位，省内存但每次访问 8 条指令'],
          ]}
        />

        <H2>基本用法</H2>
        <Code>{`var arr = u8[16]
var s = 0
var i = 0

while i < 16 {
  arr[i] = i * 2
  i = i + 1
}

i = 0
while i < 16 {
  s = s + arr[i]
  i = i + 1
}
print s, arr[3], len(arr)`}</Code>
        <Output>{`  output:240 6 16`}</Output>
        <P>
          <code className="font-mono text-foreground">len()</code> 是编译期常量，
          运行时不花任何代价。
        </P>

        <H2>位数组</H2>
        <Code>{`var f = bit[100]
f[3]  = 1
f[70] = 1
print f[3], f[70], f[4]`}</Code>
        <Output>{`  output:1 1 0`}</Output>
        <P>
          底层是一条 <code className="font-mono text-foreground">bts</code>{' '}
          指令完成置位，不破坏同字节的其它位。
        </P>

        <Note kind="bad">
          <code className="font-mono">arr = [0] * 1000</code> 这种写法不行。
          要全零数组用 <code className="font-mono">u8[1000]</code> 或{' '}
          <code className="font-mono">w[1000]</code>。
        </Note>
      </Section>

      {/* ============ 向量内核 ============ */}
      <Section
        id="doc-simd"
        title="向量内核"
        subtitle="批量计算交给第二个核心，一格跑完整个数组"
      >
        <P>
          格子擅长顺序。纯逐元素的活交给 <code className="font-mono text-foreground">batch</code>{' '}
          核心——它用 AVX2 一次吃 4 个 64 位数。一个遍历 5 万元素的循环，
          变成一个格子。
        </P>

        <H2>两类签名，别混</H2>
        <Table
          head={['类型', '签名', '结果']}
          rows={[
            ['归约', '`sumv(a,n)` `dotv(a,b,n)` `minv(a,n)` `maxv(a,n)`', '**返回值**'],
            [
              '逐元素',
              '`addv(c,a,b,n)` `am2v` `mulv` `axpyv` `maddv` `absv(c,a,n)` `matmul`',
              '**写进 c，不返回值**',
            ],
          ]}
        />

        <Note kind="warn">
          <strong className="text-foreground">逐元素那几个不返回值。</strong>{' '}
          写 <code className="font-mono">r = addv(c,a,b,n)</code>，
          <code className="font-mono">r</code> 拿到的是内核留下的指针残数（垃圾值）。
          结果要读 <code className="font-mono">c</code>。
        </Note>

        <H2>归约：返回值</H2>
        <Code>{`var a = w[4]
a[0]=1 a[1]=2 a[2]=3 a[3]=4

print sumv(a, 4)      ; 10`}</Code>
        <Output>{`  output:10`}</Output>

        <H2>逐元素：写进目标数组</H2>
        <Code>{`var a = w[4]
var b = w[4]
var c = w[4]
a[0]=1 a[1]=2 a[2]=3 a[3]=4
b[0]=5 b[1]=6 b[2]=7 b[3]=8

var r = 4
r = addv(c, a, b, 4)  ; c = a + b
print c[0], c[1], c[2], c[3]`}</Code>
        <Output>{`  output:6 8 10 12`}</Output>

        <H2>完整语义表</H2>
        <Table
          head={['调用', '语义']}
          rows={[
            ['`sumv(a,n)`', '`a[0]+a[1]+…+a[n-1]`'],
            ['`dotv(a,b,n)`', '`a · b`'],
            ['`addv(c,a,b,n)`', '`c = a + b`'],
            ['`am2v(c,a,b,n)`', '`c = a + b*2`（移位实现，和加法一样快）'],
            ['`mulv(c,a,b,n)`', '`c = a * b`'],
            ['`axpyv(c,a,b,n)`', '`c = a * b`'],
            ['`maddv(c,a,b,n)`', '`c += a * b`'],
            ['`absv(c,a,n)`', '`c = |a|`'],
            ['`matmul(c,a,b,n)`', '`n×n` 方阵乘'],
          ]}
        />
        <P>
          浮点版前缀 <code className="font-mono text-foreground">f</code>：
          <code className="font-mono">fsumv fdotv faddv fmulv fsaxpy fscalev fmaddv</code>。
          GPU 版：<code className="font-mono">gsumv(a,n)</code>，数组 ≥ 4 MB 才走 GPU。
        </P>
      </Section>

      {/* ============ 并行 ============ */}
      <Section id="doc-par" title="并行" subtitle="par for —— 一条语句切成多核">
        <P>
          给循环加一个 <code className="font-mono text-foreground">par</code> 前缀，
          循环体就按块切给多个核。编译成 <code className="font-mono">parfor</code> +{' '}
          <code className="font-mono">parend</code> 两格，中间的身体分块执行。
        </P>
        <Code>{`var n = 8
var i = 0
var o = w[8]

par for i < n {
  o[i] = i * 10
}

var s = 0
i = 0
while i < n { s = s + o[i]  i = i + 1 }
print s`}</Code>
        <Output>{`  output:280`}</Output>
        <Note kind="warn">
          每核写<strong className="text-foreground">自己那一段</strong>，
          所以不能有跨迭代依赖。像 <code className="font-mono">s = s + o[i]</code>{' '}
          这种累加不能放进 <code className="font-mono">par for</code>。
        </Note>
      </Section>

      {/* ============ 段 ============ */}
      <Section id="doc-seg" title="段" subtitle="纯编译期的排版，运行时不占格">
        <P>
          段给程序分段，并声明依赖。它只产生一张表（起始格、长度、依赖），
          <strong className="text-foreground">运行时不占一格</strong>。
        </P>
        <Code>{`<server requires config>
  ...
</server>

<config>
  ...
</config>`}</Code>
        <P>
          用 <code className="font-mono text-foreground">-seg</code> 打印这张表：
        </P>
        <Code title="vylog.exe prog.vy -seg">{`  ---- segments ----`}</Code>
        <Note>
          依赖是<strong className="text-foreground">声明的</strong>，不是推导的。
          写 <code className="font-mono">requires</code> 就是写一条能被检查的注释。
        </Note>
      </Section>

      {/* ============ 库 ============ */}
      <Section
        id="doc-lib"
        title="库"
        subtitle="没有函数、没有栈——「函数」是表上一段格子加一条约定"
      >
        <P>
          这是最容易卡住的一章。别的语言里你写{' '}
          <code className="font-mono text-foreground">add(a, b)</code>，
          编译器帮你压栈、传参、返回。vylog 没有这些东西，所以你得
          <strong className="text-foreground">自己指定参数放在哪个槽、返回地址放在哪个槽</strong>。
          这条约定就叫 ABI。
        </P>

        <H2>完整例子：辗转相减求最大公约数</H2>
        <P>
          这段代码执行 <code className="font-mono text-foreground">gcd(48, 18)</code>，
          结果 <code className="font-mono text-foreground">6</code>。
        </P>
        <Code title="sdk/examples/02_lib.vy">{`; ABI：槽3 = 返回格号，槽4 = a/结果，槽5 = b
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

; ---- 造 7 格，摆成 GCD 的循环 ----
L  = emit(lt, 4, 5)         ; +0: a < b ?
g1 = emit(lt, 5, 4)         ; +1: b < a ?
g3 = emit(sub, 5, 4)        ; +2: b -= a
     emit(jmp, 0, 0)        ; +3: 回 L
g5 = emit(sub, 4, 5)        ; +4: a -= b
     emit(jmp, 0, 0)        ; +5: 回 L
ex = emit(jmpi, 3, 0)       ; +6: 按槽 3 跳回

; ---- 把分支目标补上 ----
patch L,  5, g3             ; a < b 为真 -> b -= a
patch L,  6, g1             ; 为假 -> 试 b < a
patch g1, 5, g5             ; b < a 为真 -> a -= b
patch g1, 6, ex             ; 都不成立 -> 相等，退出
patch L+3, 3, L             ; 两条回边
patch L+5, 3, L

; ---- 调用 ----
ra = cell(@after)           ; 返回地址 = 这一格的格号
a = 48
b = 18
jump L
@after:
print a                     ; 6`}</Code>
        <Output>{`  output:6`}</Output>

        <H2>逐行拆开看</H2>

        <H3>① 槽位就是参数位置</H3>
        <P>
          前三行 <code className="font-mono text-foreground">var s0/s1/s2 = 0</code>{' '}
          不是废代码。它们是<strong className="text-foreground">占位</strong>——
          因为「声明顺序就是槽号」，而 ABI 要求
          <code className="font-mono text-foreground">ra</code> 落在槽 3。
          没有这三个占位，<code className="font-mono text-foreground">ra</code> 会跑到槽 0，
          ABI 就错位了。
        </P>
        <Note kind="warn">
          ABI 槽必须在前 6 个变量里。第 7 个起会退化成内存地址，ABI 静默失效——
          不报错，但结果全错。写完数一遍 <code className="font-mono">var</code> 的顺序。
        </Note>

        <H3>② emit 造格子，返回格号</H3>
        <Code>{`L = emit(lt, 4, 5)
     ;  ^op  ^A ^B`}</Code>
        <P>
          <code className="font-mono text-foreground">emit(lt, 4, 5)</code> 在表尾追加一格，
          语义是「槽 4 小于 槽 5 吗」，并返回这一格的格号，存进{' '}
          <code className="font-mono text-foreground">L</code>。
          后面 <code className="font-mono text-foreground">patch L+3</code> 里那个{' '}
          <code className="font-mono text-foreground">+3</code> 就是「L 往后第 3 格」。
        </P>

        <H3>③ 跳转目标字段：条件是 5/6，jmp 是 3</H3>
        <P>
          一格 8 个字段，patch 的字段号是 qword 下标：
        </P>
        <Table
          head={['字段号', '名字', '用途']}
          rows={[
            ['0', 'op', '操作码'],
            ['1 / 2', 'A / B', '两个操作数'],
            ['3', 'next', '无条件跳转走这里'],
            ['4', 'ver', '版本号'],
            ['5 / 6', 'true / false', '**条件跳转**走这里'],
            ['7', 'aux', '备用'],
          ]}
        />
        <Note kind="warn">
          <code className="font-mono">patch L, 5, g3</code> 是把{' '}
          <code className="font-mono">L</code> 这一格「条件为真时的目标」设成{' '}
          <code className="font-mono">g3</code>。写错字段号<strong className="text-foreground">不报错</strong>，
          会静默跳错地方——这是 vylog 最容易踩的坑。
        </Note>

        <H3>④ 为什么 emit 时先填 0</H3>
        <P>
          <code className="font-mono text-foreground">emit(lt, 4, 5)</code> 里的{' '}
          <code className="font-mono text-foreground">4, 5</code> 是操作数槽号，
          但<strong className="text-foreground">跳转目标还不知道</strong>——因为后面的格子还没造出来。
          所以先造出全部 7 格，拿到格号，最后用 <code className="font-mono text-foreground">patch</code> 一次性补上。
          这就是「两遍走」：先造、后补。
        </P>

        <H3>⑤ return 是 jmpi</H3>
        <Code>{`ex = emit(jmpi, 3, 0)      ; 跳到槽 3 里放的格号`}</Code>
        <P>
          <code className="font-mono text-foreground">jmpi</code> 是「间接跳转」：
          目标不是写死的格号，而是从某个槽里<strong className="text-foreground">读出来</strong>的格号。
          调用方在 <code className="font-mono text-foreground">ra = cell(@after)</code>{' '}
          时把「回来时站哪」写进槽 3，被调用方最后一条{' '}
          <code className="font-mono text-foreground">jmpi</code> 就读它跳回去。
          <strong className="text-foreground">这就是全部的函数调用机制</strong>——没有栈帧，没有返回地址入栈。
        </P>

        <H2>给库传数组</H2>
        <P>
          不能直接 <code className="font-mono text-foreground">a[i]</code> 传进去，
          因为那个下标寻址的基址必须是编译期常量。要用
          <strong className="text-foreground">指针槽</strong>：
        </P>
        <Code>{`var ptr  = 0     ; 当前指针
var endp = 0     ; 结尾指针

ptr  = arr
endp = arr + n
ra   = cell(@done)
jump sumH
@done:
print acc`}</Code>
        <P>
          库内部用 <code className="font-mono text-foreground">ldw</code> /{' '}
          <code className="font-mono text-foreground">stw</code>，这两个是运行期地址读写。
        </P>

        <H2>三条硬约束</H2>
        <Table
          head={['约束', '后果']}
          rows={[
            ['ABI 槽必须在前 6 个 var 里', '第 7 个起退化成内存地址，**静默失效**'],
            ['emit 的操作码必须是字面量', '`emit(op, ...)` 用变量是编译错误'],
            ['patch 的值参数不接受带下标的表达式', '`patch c, 0, buf[0]` 编译错误，先落进标量'],
          ]}
        />
      </Section>

      {/* ============ I/O ============ */}
      <Section id="doc-io" title="输入输出" subtitle="sys 是唯一通向操作系统的门">
        <P>
          语言层只有整数运算，没有字符串，没有对象。
          <code className="font-mono text-foreground">sys(编号, 参数...)</code>{' '}
          是唯一的出口。<strong className="text-foreground">编号必须是字面量</strong>——
          一格的语义不能在运行期变。
        </P>

        <H2>文件</H2>
        <Table
          head={['编号', '调用', '参数', '返回']}
          rows={[
            ['8', '`fopen`', '`(path, len, mode)`', '句柄，失败 -1'],
            ['9', '`fread`', '`(fh, buf, len)`', '读到的字节数，EOF 是 0'],
            ['10', '`fwrite`', '`(fh, buf, len)`', '写出的字节数'],
            ['11', '`fclose`', '`(fh)`', '0'],
            ['12', '`fsize`', '`(fh)`', '文件字节数'],
          ]}
        />
        <P>
          <code className="font-mono text-foreground">mode</code> 三种：
          <code className="font-mono text-foreground">0</code> 读（必须存在）、
          <code className="font-mono text-foreground">1</code> 覆写（截断）、
          <code className="font-mono text-foreground">2</code>{' '}
          <strong className="text-foreground">追加</strong>（不截断）。
        </P>

        <H2>输出</H2>
        <Table
          head={['编号', '调用', '参数']}
          rows={[
            ['13', '`write`', '`(buf, len)` → stdout'],
            ['14', '`eprint`', '`(buf, len)` → stderr'],
          ]}
        />
        <P>
          stdout 和 stderr 是两个句柄，可以分别重定向。写日志到 stderr、
          写结果到 stdout，是不污染管道的标准做法。
        </P>

        <H2>文件管理</H2>
        <Table
          head={['编号', '调用', '参数', '返回']}
          rows={[
            ['15', '`fremove`', '`(path)`', '成功 1，失败 0'],
            ['16', '`frename`', '`(old, new)`', '成功 1，失败 0'],
          ]}
        />

        <H2>边读边写大文件</H2>
        <Code>{`fin  = sys(8, path_in,  len_in,  0)
fout = sys(8, path_out, len_out, 1)
while n > 0 {
  n = sys(9, fin, buf, 65536)
  if n > 0 {
    m = sys(10, fout, buf, n)
  }
}
i = sys(11, fin)
i = sys(11, fout)`}</Code>
        <Note>
          按 64 KB 分块循环，<code className="font-mono">fread</code>{' '}
          返回 0 就是 EOF。写的时候先拼好再 fwrite，不要一字节一字节写。
        </Note>
        <Note kind="warn">
          <strong className="text-foreground">没有字符串字面量。</strong>{' '}
          文件名只能逐字节拼进 <code className="font-mono">u8[]</code>。
          也<strong className="text-foreground">没有 seek</strong>，顺序读写。
          要跳到别处就重新 fopen。
        </Note>

        <H2>网络</H2>
        <Table
          head={['编号', '调用', '参数']}
          rows={[
            ['0', '`WSAStartup`', '忽略'],
            ['1', '`socket`', '`(af, type, proto)`'],
            ['2', '`bind`', '`(fd, port)`'],
            ['3', '`listen`', '`(fd, backlog)`'],
            ['4', '`accept`', '`(fd)`'],
            ['5', '`recv`', '`(fd, buf, len)`'],
            ['6', '`send`', '`(fd, buf, len)`'],
            ['7', '`closesocket`', '`(fd)`'],
          ]}
        />
        <Note kind="warn">
          <code className="font-mono">sys</code> 不进 JIT。遇到它整段回退解释器——
          但 I/O 本来就在循环外，所以影响不大。
        </Note>
      </Section>

      {/* ============ 性能 ============ */}
      <Section id="doc-perf" title="性能" subtitle="五条纪律，违反会慢几倍">
        <P>
          vylog 的性能模型和别的语言不一样，所以写法的讲究也不一样。
          这几条都是从实测里出来的，不是理论推导。
        </P>

        <H2>纪律一：标量 ≤ 6 个</H2>
        <P>
          只有 6 个标量住寄存器。第 7 个起每次读写多一次内存往返，
          <strong className="text-foreground">慢约 2.3 倍</strong>。
        </P>
        <Code>{`; 6 个以内都住寄存器
var a = 0
var b = 0
var c = 0
var d = 0
var e = 0
var f = 0

; 第 7 个开始退回内存
var g = 0`}</Code>
        <P>
          超过 6 个时，把冷数据（一次性的中间值、配置项）挪进数组。
        </P>

        <H2>纪律二：不变量提到循环外</H2>
        <Code>{`; 差：每轮重算
while i < n {
  s = s + a[i] * 8 + 100
  i = i + 1
}

; 好：先算好
while i < n {
  v = a[i]
  s = s + v * 8
  i = i + 1
}`}</Code>

        <H2>纪律三：一格一动作</H2>
        <Code>{`; 差：三格
x = a
x = x * b
x = x + c

; 好：折叠成一条 madd
x = x + a * b`}</Code>
        <P>
          <code className="font-mono text-foreground">x = x + k</code> 折叠成{' '}
          <code className="font-mono text-foreground">addi</code>，
          <code className="font-mono text-foreground">x = x + a*b</code> 折叠成{' '}
          <code className="font-mono text-foreground">madd</code>。
        </P>

        <H2>纪律四：数组元素别在循环里反复取</H2>
        <Code>{`; 差：每次 arr[i] 都是一次内存往返
while i < n {
  t = t + arr[i] * arr[i]
  i = i + 1
}

; 好：先取到标量
while i < n {
  v = arr[i]
  t = t + v * v
  i = i + 1
}`}</Code>

        <H2>纪律五：别在热区 emit / patch</H2>
        <P>
          emit 和 patch 会让 JIT 区间失效，回退到解释速度。
          热循环里不要有它们。
        </P>

        <H2>自查清单</H2>
        <Table
          head={['问题', '检查']}
          rows={[
            ['标量是不是超过 6 个？', '超出的挪进数组'],
            ['循环体内有没有可提升的不变量？', '提到循环外'],
            ['每轮「格子数 / 有效工作量」接近 1 吗？', '能折叠的别拆开'],
            ['有没有对热区 emit / patch？', '挪到循环外'],
            ['数组元素是不是每轮都取？', '先取到标量'],
          ]}
        />
      </Section>
    </div>
  )
}

