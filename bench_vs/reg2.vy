        ldi r0, 3000000
        ldi r1, 0
        ldi r2, 0
top:    lt r1, r0, @body, @done
body:   mov r3, r1
        mul r3, r1
        add r2, r3
        inc r1
        jmp top
done:   out r2
        halt
