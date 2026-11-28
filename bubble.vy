var n = 8
var arr = [5, 3, 9, 1, 7, 2, 8, 4]
var i = 0
var j = 0
var tmp = 0
for i < n {
    j = 0
    for j < 7 {
        if arr[j + 1] < arr[j] {
            tmp = arr[j]
            arr[j] = arr[j + 1]
            arr[j + 1] = tmp
        }
        j = j + 1
    }
    i = i + 1
}
i = 0
for i < n {
    print arr[i]
    i = i + 1
}
