package main

// 结构差异组的对手：Go 版「把程序当数据，用 switch 解释执行」。
// 对齐 bench_vs/diff1.vy：4 轮 × 200000 次内循环 × 3 格。
import (
	"fmt"
	"time"
)

type cell struct{ op, a, b, next, ttrue, tfalse uint64 }

const maxc = 8192

var g [maxc]cell
var slots [32]uint64
var sink uint64

func walk(pc uint64, budget uint64) uint64 {
	var steps uint64
	for steps < budget {
		if pc >= maxc {
			break
		}
		c := &g[pc]
		switch c.op {
		case 0:
			pc = c.next
		case 1:
			slots[c.a] = c.b
			pc = c.next
		case 4:
			slots[c.a] += c.b
			pc = c.next
		case 8:
			pc = c.next
		case 17:
			if slots[c.a] < slots[c.b] {
				pc = c.ttrue
			} else {
				pc = c.tfalse
			}
		case 12:
			sink = slots[0]
			return steps
		default:
			return steps
		}
		steps++
	}
	return steps
}

func benchDiff1() {
	for i := range g {
		g[i] = cell{}
	}
	for i := range slots {
		slots[i] = 0
	}
	const n = 200000
	g[0] = cell{4, 0, 0, 1, 0, 0}
	g[1] = cell{4, 1, 1, 2, 0, 0}
	g[2] = cell{17, 1, 2, 0, 0, 3}
	g[3] = cell{12, 0, 0, 4, 0, 0}
	slots[2] = n
	for round := uint64(0); round < 4; round++ {
		slots[1] = 0
		g[0].b = round
		walk(0, 10000000)
	}
	sink = slots[0]
}

func main() {
	best := int64(1 << 62)
	for k := 0; k < 5; k++ {
		t0 := time.Now()
		benchDiff1()
		if d := time.Since(t0).Nanoseconds(); d < best {
			best = d
		}
	}
	fmt.Printf("diff1   Go-switch   %14.3f ns  result=%d\n", float64(best), slip())
}

func slip() uint64 { return slots[0] }
