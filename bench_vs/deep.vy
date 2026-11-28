var s = 0
var i = 0
var j = 0
var k = 0
for i < 3 {
 j = 0
 for j < 3 {
  k = 0
  for k < 3 {
   if i != j {
    s = s + 1
   }
   k = k + 1
  }
  j = j + 1
 }
 i = i + 1
}
print s
