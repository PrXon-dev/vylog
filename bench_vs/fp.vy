; fp.vy -- f64 coverage for the regression harness.
;
; Every value here is chosen so the expected output is exact and
; readable. They cover the paths that were broken at some point and
; would break silently again:
;   * fadd/fsub/fmul/fdiv between two *variables* (no literal in the
;     expression, so type propagation has to come from the variable)
;   * float literal -> variable -> arithmetic, i.e. exponent != 0
;   * negative literal, unary minus on an expression
;   * comparison against a float literal driving a loop
;   * printing across magnitudes (fixed point vs scientific)
var a = 0
var b = 0
var c = 0
var n = 0

; --- variable-to-variable arithmetic (type propagation) ---
a = 1.5
b = 2.25
c = a + b
print c
c = b - a
print c
a = 10.0
b = 4.0
c = a / b
print c
c = a * b
print c

; --- negative values ---
a = -2.5
print a
b = -a
print b

; --- printing across magnitudes ---
a = 0.001
print a
a = 123.456
print a
a = 1000000.0
print a

; --- float comparison in a loop condition ---
a = 0.0
b = 0.0
while a < 4.0 {
  b = b + 1.25
  a = a + 2.0
}
print a
print b
