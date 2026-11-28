package main

import (
	"fmt"
	"os"
	"strconv"
	"time"
)

// 对 diff2.vy 的诚实等价物。
//
// Vylog 侧：循环体是一格「程序数据」，每 100000 轮被 patch 成新的常数，
// 然后直接跳进去跑——被改写的是正在执行的那条指令。
//
// Go 侧：编译好的循环体不能改写。要让「同一段代码的语义在运行中变化」，
// 只能把代码降级成数据，每轮读出来再 switch。这不是偷懒写法，
// 是 Go 里唯一诚实的写法：语言没有「可改写的执行体」这种东西。
func main() {
	n := uint64(400000)
	if len(os.Args) > 1 {
		v, _ := strconv.ParseUint(os.Args[1], 10, 64)
		n = v
	}

	type inst struct{ op, operand uint64 }
	const opAdd = 1

	prog := []inst{{opAdd, 3}}
	var i, acc, k, hot uint64
	k = 3

	t0 := time.Now()
	for i < n {
		hot++
		if hot == 100000 {
			k += 4
			prog[0].operand = k
			hot = 0
		}
		i++
		ci := &prog[0] // 每轮重新读「代码」
		switch ci.op {
		case opAdd:
			acc += ci.operand
		}
	}
	el := time.Since(t0)
	fmt.Printf("acc= %d\nelapsed= %d ns\n", acc, el.Nanoseconds())
}
