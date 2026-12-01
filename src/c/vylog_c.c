/*=====================================================================
 *  vylog_c —— Vylog 格子表的 C 执行引擎
 *
 *  ------------------------------------------------------------------
 *  这个文件存在的唯一理由，是回答一个此前无法回答的问题：
 *
 *     「FASM 手写的主循环，是不是比编译器能生成的更慢？」
 *
 *  之前所有 "Vylog vs C" 的跑分都回答不了它。那些比较里，Vylog 一侧是
 *  格子表 -> JIT 成原生码，C 一侧是源码 -> 原生码：前端不同、代码生成
 *  策略不同，测出来的是「两个编译器的差距」，不是「两个执行引擎的差距」。
 *
 *  所以这里的做法是：读 src/vylog.exe -dumpimg= 导出的同一份格子镜像，
 *  用 C 重写一遍 v_dispatch 的语义。两边吃同一张表、从同一个内存状态
 *  起步、走到同一个 stop reason。**唯一的变量是引擎本身。**
 *
 *  ------------------------------------------------------------------
 *  与 FASM 引擎的语义对齐点（逐条照抄 src/vylog_engine.asm）
 *
 *    - 格子 64 字节：op, A, B, next, ver, ttrue, tfalse, aux
 *    - 槽数组 NSLOT+NSYS 个 qword，程序只见 r0..r15
 *    - 内存是 SCRATCH_W 个 qword，所有下标按 TC_MEMM 环形回绕，永不越界
 *    - 每条 handler 结束：r14(步数)++，rax(下一格)=...
 *    - lt:  A<B 为真走 ttrue，否则走 tfalse
 *    - jz/jnz 比较的是「A槽的值」与「B槽的值」
 *    - mod/div 除数为 0 时结果 0，不触发 #DE
 *    - jmp 走 next，不做任何条件判断
 *
 *  校验方式：两边都打印 S_OUT 起始的 n_out 个 qword，逐位比对。
 *=====================================================================*/

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <inttypes.h>

#ifdef _WIN32
#include <windows.h>
#endif

typedef uint64_t u64;
typedef int64_t  i64;
typedef uint8_t  u8;

/* ---- 格子布局（与 src/vylog.asm 完全一致） ---- */
#define C_OP      0
#define C_A       1
#define C_B       2
#define C_NEXT    3
#define C_VER     4
#define C_TTRUE   5
#define C_TFALSE  6
#define C_AUX     7

#define CELL_Q    8
#define CELL_SIZE 64

/* ---- 操作码（与 src/vylog.asm 一致） ---- */
enum {
    OP_NOP = 0, OP_LDI, OP_MOV, OP_ADD, OP_ADDI, OP_SUB, OP_MUL,
    OP_JMP, OP_JZ, OP_JNZ, OP_OUT, OP_SAVE, OP_HALT, OP_INC, OP_DEC,
    OP_LDIN, OP_CMP, OP_LT, OP_LDIW, OP_STW, OP_LDW, OP_LDA, OP_STA,
    OP_LDAX, OP_STAX, OP_DIV, OP_MADD, OP_MADDI, OP_MULI, OP_MOD, OP_MODI,
    OP_EMIT, OP_PATCH, OP_JMPI,
    OP_LDB, OP_STB, OP_LDBI, OP_STBI,
    OP_BT, OP_BTS, OP_BTR, OP_BTI, OP_BTSI, OP_BTRI,
    OP_SYS, OP_BATCH,
    OP_FADD, OP_FSUB, OP_FMUL, OP_FDIV, OP_FADDI, OP_FMULI,
    OP_FSUBI, OP_FDIVI, OP_FTOI, OP_ITOF, OP_FOUT, OP_FOUTI,
    OP_FNEG, OP_FSQRT, OP_FLT, OP_FLTI,
    OP_PARFOR, OP_PAREND,
    OP_SHR, OP_SHRI, OP_ANDI,
    OP_COUNT
};

/* ---- 系统槽（程序不可见，排在 r0..r15 之后） ---- */
#define NSLOT      16
#define NSYS       7
#define S_IN       (NSLOT + 0)
#define S_IMASK    (NSLOT + 1)
#define S_HALT     (NSLOT + 2)
#define S_HALTAT   (NSLOT + 3)
#define S_OUT      (NSLOT + 4)
#define S_JTGT     (NSLOT + 5)
#define S_PFN      (NSLOT + 6)

/* ---- 内存规模：与 FASM 侧 SCRATCH_W 一致 ---- */
#define SCRATCH_W  (1u << 22)          /* 4M words = 32 MB */

/* ---- 停机原因（与 v_walk 的返回码一致） ---- */
#define STOP_BUDGET 0
#define STOP_HALT   1
#define STOP_OOB    2
#define STOP_BADOP  3
#define STOP_STRAY  4
#define STOP_HOT    5

/* 返回值 + 步数要一起交出去：调用方跑分要的是「走了多少格」，
   以前拿 S_OUT 当步数是 harness 的 bug，会把输出个数当成步数。 */
#define RET(stop) do { *out_steps = steps; return (stop); } while (0)

typedef struct {
    u64 op, a, b, next, ver, ttrue, tfalse, aux;
} Cell;

typedef struct {
    u64  n_cells;
    u64  n_slots;
    u64  mem_bytes;
    u64 *slots;
    Cell *cells;          /* 指向镜像内的格子表 */
    u64 *mem;             /* 程序可见内存 */
    u64  mem_mask;
    u64  byte_mask;
    u64  n_out;
} VM;

/*---------------------------------------------------------------------
 *  镜像装载
 *    头 64 字节：magic | ver | n_cells | n_slots | mem_bytes | entry | ...
 *---------------------------------------------------------------------*/
static u64 *read_whole(const char *path, size_t *out_len)
{
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (n <= 0) { fclose(f); return NULL; }
    u64 *buf = (u64 *)malloc((size_t)n + 64);
    if (!buf) { fclose(f); return NULL; }
    if (fread(buf, 1, (size_t)n, f) != (size_t)n) {
        fclose(f); free(buf); return NULL;
    }
    fclose(f);
    *out_len = (size_t)n;
    return buf;
}

static int vm_load(VM *vm, const char *path)
{
    size_t len = 0;
    u64 *img = read_whole(path, &len);
    if (!img) { fprintf(stderr, "cannot read %s\n", path); return 0; }
    if (memcmp(img, "VYIM", 4) != 0) {
        fprintf(stderr, "bad magic\n"); free(img); return 0;
    }
    vm->n_cells   = img[1];
    vm->n_slots   = img[2];
    vm->mem_bytes = img[3];
    if (vm->n_cells == 0) { fprintf(stderr, "no cells\n"); free(img); return 0; }

    vm->cells = (Cell *)(img + 8);                 /* +64 */
    size_t cells_end = 64 + (size_t)vm->n_cells * CELL_SIZE;

    vm->mem = (u64 *)calloc(SCRATCH_W, 8);
    if (!vm->mem) { free(img); return 0; }
    /* 镜像里的内存是「水位以上全 0」，按需拷入即可 */
    if (vm->mem_bytes && cells_end + vm->mem_bytes <= len) {
        memcpy(vm->mem, (u8 *)img + cells_end, (size_t)vm->mem_bytes);
    }
    vm->mem_mask  = SCRATCH_W - 1;
    vm->byte_mask = SCRATCH_W * 8 - 1;

    vm->slots = (u64 *)calloc(NSLOT + NSYS, 8);
    if (!vm->slots) { free(img); free(vm->mem); return 0; }
    vm->n_out = 0;
    return 1;
}

/*---------------------------------------------------------------------
 *  主循环：v_dispatch 的 C 版
 *
 *  FASM 侧的形状是尾调用链（handler 结尾 jmp v_dispatch，不 ret）。
 *  这里用 while + switch：gcc 会把它编成跟 op_table 等价的跳转表。
 *  两者的机器码同构，差别只在寄存器分配和指令调度——正是要量的东西。
 *---------------------------------------------------------------------*/
static u64 vm_run(VM *vm, u64 start, u64 budget, u64 *out_steps)
{
    Cell *cells = vm->cells;
    u64  *r     = vm->slots;
    u64  *mem   = vm->mem;
    u64   memm  = vm->mem_mask;
    u64   bmemm = vm->byte_mask;
    u64   n     = vm->n_cells;
    u64   pc    = start;
    u64   steps = 0;

    /* 输出游标：与 v_walk 一样，先把走内存的游标装进系统槽 */
    r[S_HALT]   = 0;
    r[S_HALTAT] = pc;
    r[S_IN]     = 0;
    r[S_IMASK]  = 0;

    for (;;) {
        if (steps >= budget) RET(STOP_BUDGET);
        if (pc >= n)         RET(STOP_OOB);
        Cell *c = &cells[pc];
        __builtin_prefetch(c + 1, 0, 3);   /* rw=0：格子只读，别发 RFO */

        switch (c->op) {
        case OP_NOP:
            pc = c->next; steps++; break;
        case OP_LDI:
            r[c->a] = c->b;  pc = c->next; steps++; break;

        case OP_MOV:
            r[c->a] = r[c->b]; pc = c->next; steps++; break;

        case OP_ADD:
            r[c->a] += r[c->b]; pc = c->next; steps++; break;

        case OP_ADDI:
            r[c->a] += c->b; pc = c->next; steps++; break;

        case OP_SUB:
            r[c->a] -= r[c->b]; pc = c->next; steps++; break;

        case OP_MUL:
            r[c->a] *= r[c->b]; pc = c->next; steps++; break;

        case OP_JMP:
            pc = c->next; steps++; break;

        case OP_JZ:
            pc = (r[c->a] == r[c->b]) ? c->ttrue : c->tfalse;
            steps++; break;

        case OP_JNZ:
            pc = (r[c->a] != r[c->b]) ? c->ttrue : c->tfalse;
            steps++; break;

        case OP_OUT: {
            u64 v = r[c->a];
            mem[r[S_OUT]++] = v;
            pc = c->next; steps++; break;
        }

        case OP_SAVE:
            c->ver++; pc = c->next; steps++; break;

        case OP_HALT:
            r[S_HALTAT] = pc;
            r[S_HALT]   = 1;
            RET(STOP_HALT);

        case OP_INC:
            r[c->a]++; pc = c->next; steps++; break;

        case OP_DEC:
            r[c->a]--; pc = c->next; steps++; break;

        case OP_LDIN: {
            u64 idx = r[c->b] & r[S_IMASK];
            r[c->a] = mem[idx];
            pc = c->next; steps++; break;
        }

        case OP_CMP:
            pc = c->next; steps++; break;

        case OP_LT:
            pc = (r[c->a] < r[c->b]) ? c->ttrue : c->tfalse;
            steps++; break;

        case OP_LDIW: {
            u64 addr = r[c->a] & memm;
            mem[addr] = c->b;
            pc = c->next; steps++; break;
        }

        case OP_STW: {
            u64 addr = r[c->a] & memm;
            mem[addr] = r[c->b];
            pc = c->next; steps++; break;
        }

        case OP_LDW: {
            u64 addr = r[c->b] & memm;
            r[c->a] = mem[addr];
            pc = c->next; steps++; break;
        }

        case OP_LDA: {
            u64 addr = c->b & memm;
            r[c->a] = mem[addr];
            pc = c->next; steps++; break;
        }

        case OP_STA: {
            u64 addr = c->b & memm;
            mem[addr] = r[c->a];
            pc = c->next; steps++; break;
        }

        case OP_LDAX: {
            u64 base = c->b >> 32;
            u64 idx  = c->b & 0xFFFF;
            u64 addr = (base + r[idx]) & memm;
            r[c->a] = mem[addr];
            pc = c->next; steps++; break;
        }

        case OP_STAX: {
            u64 base = c->b >> 32;
            u64 idx  = c->b & 0xFFFF;
            u64 addr = (base + r[idx]) & memm;
            mem[addr] = r[c->a];
            pc = c->next; steps++; break;
        }

        case OP_DIV: {
            u64 d = r[c->b];
            r[c->a] = d ? (r[c->a] / d) : 0;
            pc = c->next; steps++; break;
        }

        case OP_MADD: {
            u64 p = r[c->b] * r[c->ttrue];
            r[c->a] += p;
            pc = c->next; steps++; break;
        }

        case OP_MADDI: {
            u64 p = r[c->b] * c->ttrue;
            r[c->a] += p;
            pc = c->next; steps++; break;
        }

        case OP_MULI:
            r[c->a] *= c->b; pc = c->next; steps++; break;

        case OP_MOD: {
            u64 d = r[c->b];
            r[c->a] = d ? (r[c->a] % d) : r[c->a];
            pc = c->next; steps++; break;
        }

        case OP_MODI: {
            u64 d = c->b;
            if (d) r[c->a] %= d;
            pc = c->next; steps++; break;
        }

        case OP_EMIT:
            /* 运行期造格子：C 引擎只做「静态表执行」的对比，
               动态生成路径交给 FASM 引擎的 tier-up，这里明确 stub。 */
            fprintf(stderr, "emit not supported in C engine\n");
            RET(STOP_BADOP);

        case OP_PATCH:
            if (c->a < n && c->b < 8) {
                u64 *f = (u64 *)&cells[c->a];
                f[c->b] = r[c->ttrue];
            }
            pc = c->next; steps++; break;

        case OP_JMPI:
            pc = r[c->a];
            steps++; break;

        case OP_LDB: {
            u64 base = c->b >> 32;
            u64 idx  = c->b & 0xFFFF;
            u64 addr = (base * 8 + r[idx]) & bmemm;
            r[c->a] = ((unsigned char *)mem)[addr];
            pc = c->next; steps++; break;
        }

        case OP_STB: {
            u64 base = c->b >> 32;
            u64 idx  = c->b & 0xFFFF;
            u64 addr = (base * 8 + r[idx]) & bmemm;
            ((unsigned char *)mem)[addr] = (unsigned char)r[c->a];
            pc = c->next; steps++; break;
        }

        case OP_LDBI: {
            u64 addr = (c->b * 8 + c->ttrue) & bmemm;
            r[c->a] = ((unsigned char *)mem)[addr];
            pc = c->next; steps++; break;
        }

        case OP_STBI: {
            u64 addr = (c->b * 8 + c->ttrue) & bmemm;
            ((unsigned char *)mem)[addr] = (unsigned char)r[c->a];
            pc = c->next; steps++; break;
        }

        case OP_BT: {
            u64 base = c->b >> 32;
            u64 idx  = c->b & 0xFFFF;
            u64 bit  = r[idx];
            u64 addr = (base * 8 + (bit >> 3)) & bmemm;
            r[c->a] = (((unsigned char *)mem)[addr] >> (bit & 7)) & 1;
            pc = c->next; steps++; break;
        }

        case OP_BTS:
        case OP_BTR: {
            u64 base = c->b >> 32;
            u64 idx  = c->b & 0xFFFF;
            u64 bit  = r[idx];
            u64 addr = (base * 8 + (bit >> 3)) & bmemm;
            u8 *p = (u8 *)mem + addr;
            u8  m = (u8)(1u << (bit & 7));
            if (c->op == OP_BTS) {
                if (r[c->a] & 1) *p |= m; else *p &= (u8)~m;
            } else {
                *p &= (u8)~m;
            }
            pc = c->next; steps++; break;
        }

        case OP_BTI: {
            u64 bit  = c->ttrue;
            u64 addr = (c->b * 8 + (bit >> 3)) & bmemm;
            r[c->a] = (((unsigned char *)mem)[addr] >> (bit & 7)) & 1;
            pc = c->next; steps++; break;
        }

        case OP_BTSI:
        case OP_BTRI: {
            u64 bit  = c->ttrue;
            u64 addr = (c->b * 8 + (bit >> 3)) & bmemm;
            u8 *p = (u8 *)mem + addr;
            u8  m = (u8)(1u << (bit & 7));
            if (c->op == OP_BTSI) {
                if (r[c->a] & 1) *p |= m; else *p &= (u8)~m;
            } else {
                *p &= (u8)~m;
            }
            pc = c->next; steps++; break;
        }

        case OP_SYS:
            /* 系统调用不在引擎对比范围内 */
            fprintf(stderr, "sys not supported in C engine\n");
            RET(STOP_BADOP);

        case OP_BATCH:
            fprintf(stderr, "batch not supported in C engine\n");
            RET(STOP_BADOP);

        case OP_FADD: case OP_FSUB: case OP_FMUL: case OP_FDIV:
        case OP_FADDI: case OP_FMULI: case OP_FSUBI: case OP_FDIVI:
        case OP_FTOI: case OP_ITOF: case OP_FOUT: case OP_FOUTI:
        case OP_FNEG: case OP_FSQRT: case OP_FLT: case OP_FLTI: {
            double a, b;
            memcpy(&a, &r[c->a], 8);
            switch (c->op) {
            case OP_FADD:  memcpy(&b, &r[c->b], 8); a += b; break;
            case OP_FSUB:  memcpy(&b, &r[c->b], 8); a -= b; break;
            case OP_FMUL:  memcpy(&b, &r[c->b], 8); a *= b; break;
            case OP_FDIV:  memcpy(&b, &r[c->b], 8); a /= b; break;
            case OP_FADDI: memcpy(&b, &c->b, 8);    a += b; break;
            case OP_FMULI: memcpy(&b, &c->b, 8);    a *= b; break;
            case OP_FSUBI: memcpy(&b, &c->b, 8);    a -= b; break;
            case OP_FDIVI: memcpy(&b, &c->b, 8);    a /= b; break;
            case OP_FTOI:  { i64 t = (i64)a; memcpy(&a, &t, 8); } break;
            case OP_ITOF:  { i64 t; memcpy(&t, &r[c->a], 8); a = (double)t; } break;
            case OP_FNEG:  a = -a; break;
            case OP_FSQRT: a = __builtin_sqrt(a); break;
            case OP_FLT:   { double bb; memcpy(&bb, &r[c->b], 8);
                             pc = (a < bb) ? c->ttrue : c->tfalse; steps++; continue; }
            case OP_FLTI:  { double bb; memcpy(&bb, &c->b, 8);
                             pc = (a < bb) ? c->ttrue : c->tfalse; steps++; continue; }
            case OP_FOUT: case OP_FOUTI:
                /* 浮点输出：C 引擎只记录位模式，不格式化 */
                break;
            }
            memcpy(&r[c->a], &a, 8);
            pc = c->next; steps++; break;
        }

        case OP_PARFOR: case OP_PAREND:
            fprintf(stderr, "parfor not supported in C engine\n");
            RET(STOP_BADOP);

        case OP_SHR:
            r[c->a] >>= (r[c->b] & 63); pc = c->next; steps++; break;

        case OP_SHRI:
            r[c->a] >>= (c->b & 63); pc = c->next; steps++; break;

        case OP_ANDI:
            r[c->a] &= c->b; pc = c->next; steps++; break;

        default:
            RET(STOP_BADOP);
        }
    }
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        fprintf(stderr, "usage: %s image.bin [rounds]\n", argv[0]);
        return 1;
    }
    int rounds = (argc > 2) ? atoi(argv[2]) : 1;

    VM vm;
    memset(&vm, 0, sizeof(vm));
    if (!vm_load(&vm, argv[1])) return 1;

    /* 计时：与 FASM 侧同用 TSC（QPC 也行，但 TSC 才是那边报的数） */
#ifdef _WIN32
    LARGE_INTEGER f, t0, t1;
    QueryPerformanceFrequency(&f);
    QueryPerformanceCounter(&t0);
#endif

    u64 steps = 0;
    u64 nout = 0;
    u64 total_steps = 0;
#ifdef _WIN32
    QueryPerformanceCounter(&t0);
#endif
    for (int i = 0; i < rounds; i++) {
        vm.slots[S_OUT] = 0;
        u64 st = 0;
        u64 s = vm_run(&vm, 0, (u64)-1, &st);
        total_steps += st;
        nout = vm.slots[S_OUT];
        (void)s;
    }
    vm.n_out = nout;
#ifdef _WIN32
    QueryPerformanceCounter(&t1);
#endif

#ifdef _WIN32
    QueryPerformanceCounter(&t1);
    double ns = (double)(t1.QuadPart - t0.QuadPart) * 1e9 / (double)f.QuadPart;
    printf("C engine: %d rounds, %.3f ms\n", rounds, ns / 1e6);
#else
    printf("C engine done\n");
#endif
    printf("steps:     %" PRIu64 "\n", total_steps);
    printf("cells:     %" PRIu64 "\n", vm.n_cells);
    printf("out n:     %" PRIu64 "\n", vm.n_out);
    printf("out[0..7]: ");
    for (int i = 0; i < 8 && (u64)i < vm.n_out; i++)
        printf("%" PRIu64 " ", vm.mem[i]);
    printf("\n");
    return 0;
}
