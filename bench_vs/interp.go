package main

import (
	"fmt"
	"time"
)

// 与 Vylog 完全同构的解释器：64 字节格 + 操作码表分派
const (
	OP_NOP = iota
	OP_LDI
	OP_MOV
	OP_ADD
	OP_ADDI
	OP_SUB
	OP_MUL
	OP_JMP
	OP_JZ
	OP_JNZ
	OP_OUT
	OP_SAVE
	OP_HALT
	OP_INC
	OP_DEC
	OP_LDIN
	OP_CMP
	OP_LT
	OP_LDIW
	OP_STW
	OP_LDW
	OP_LDA
	OP_STA
)

type cell struct {
	op, a, b, next, ver, ttrue, tfalse, aux uint64
}

func main() {
	var n = uint64(3000000)
	var mem [16]uint64
	var cells []cell
	e := func(op, a, b uint64) *cell {
		cells = append(cells, cell{op: op, a: a, b: b, next: uint64(len(cells) + 1)})
		return &cells[len(cells)-1]
	}
	e(OP_LDI, 10, n)
	e(OP_STA, 10, 0) // n -> mem[0]
	e(OP_LDI, 10, 0)
	e(OP_STA, 10, 1) // i -> mem[1]
	e(OP_LDI, 10, 0)
	e(OP_STA, 10, 2) // s -> mem[2]
	top := uint64(len(cells))
	e(OP_LDA, 10, 1)
	e(OP_LDA, 11, 0)
	c := e(OP_LT, 10, 11)
	c.ttrue, c.tfalse = c.next, 0 // 真: 继续; 假: 补后面
	tbody := c.ttrue
	_ = tbody
	e(OP_LDA, 10, 2) // s
	e(OP_LDA, 11, 1) // i
	e(OP_MUL, 11, 11)
	e(OP_ADD, 10, 11)
	e(OP_STA, 10, 2)
	e(OP_LDA, 10, 1)
	e(OP_LDI, 11, 1)
	e(OP_ADD, 10, 11)
	e(OP_STA, 10, 1)
	j := e(OP_JMP, 0, 0)
	j.next = top
	exit := uint64(len(cells))
	cells[tbody-1].tfalse = exit
	e(OP_OUT, 2, 0)
	e(OP_HALT, 0, 0)

	pc := uint64(0)
	t0 := time.Now()
	steps := uint64(0)
	for {
		ci := &cells[pc]
		steps++
		switch ci.op {
		case OP_LDI:
			mem[ci.a] = ci.b
		case OP_ADD:
			mem[ci.a] += mem[ci.b]
		case OP_MUL:
			mem[ci.a] *= mem[ci.b]
		case OP_LDA:
			mem[ci.a] = mem[ci.b]
		case OP_STA:
			mem[ci.b] = mem[ci.a]
		case OP_LT:
			if mem[ci.a] < mem[ci.b] {
				pc = ci.ttrue
			} else {
				pc = ci.tfalse
			}
			continue
		case OP_JMP:
			pc = ci.next
			continue
		case OP_OUT:
			_ = mem[ci.a]
		case OP_HALT:
			goto done
		}
		pc = ci.next
	}
done:
	el := time.Since(t0)
	fmt.Printf("steps= %d\nelapsed= %d ns\n", steps, el.Nanoseconds())
}
