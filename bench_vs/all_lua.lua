-- 六语言跑分 · LuaJIT 版
-- Lua 5.1 只有 double，64 位整数要靠 ffi 的 uint64_t。
-- 于是有两个版本：浮点版（快但丢精度）和 ffi 版（准但慢）。
-- 这里报 ffi 版，因为它和 C/Go 的结果逐位可比。
local ffi = require("ffi")
local bit = require("bit")
local C = ffi.C

ffi.cdef[[
  typedef unsigned long long u64;
  typedef long long i64;
  bool QueryPerformanceCounter(void*);
  bool QueryPerformanceFrequency(void*);
]]

local freq = ffi.new("i64[1]")
C.QueryPerformanceFrequency(freq)
local counter = ffi.new("i64[1]")

local function now_ns()
  C.QueryPerformanceCounter(counter)
  return tonumber(counter[0]) * 1e9 / tonumber(freq[0])
end

local u64 = ffi.typeof("u64")

local function b_sum(n)
  local s = u64(0)
  local i = 0
  while i < n do
    local iv = u64(i)
    s = s + iv * iv
    i = i + 1
  end
  return s
end

local function b_biz(n)
  local total = u64(0)
  local i = 0
  while i < n do
    local iv = u64(i)
    local tmp = iv * u64(37) + u64(11)
    local amt = tmp - (tmp / u64(100)) * u64(100)
    if amt < u64(20) then total = total + amt * u64(3) end
    if amt < u64(50) then total = total + amt * u64(2) end
    if amt < u64(80) then total = total + amt end
    if amt > u64(90) then total = total + u64(5) end
    total = total + u64(7)
    i = i + 1
  end
  return total
end

local function b_core(n)
  local a, b, c, d, e, f = u64(1), u64(2), u64(3), u64(4), u64(5), u64(6)
  local K, A = u64(1664525), u64(1013904223)
  local i = 0
  while i < n do
    i = i + 1
    a = a * K + A
    b = b * K + A
    c = c * K + A
    d = d * K + A
    e = e * K + A
    f = f * K + A
  end
  return a + b + c + d + e + f
end

local function b_arr(n)
  local a = ffi.new("u64[8]", {1, 2, 3, 4, 5, 6, 7, 8})
  local s = u64(0)
  local j = 0
  local i = 0
  while i < n do
    i = i + 1
    s = s + a[j]
    j = j + 1
    if j == 8 then j = 0 end
  end
  return s
end

local cases = {
  {"sum", b_sum, u64(3000000)},
  {"biz", b_biz, u64(2000000)},
  {"core", b_core, u64(200000)},
  {"arr", b_arr, u64(1000000)},
}

for _, c in ipairs(cases) do
  local name, fn, n = c[1], c[2], c[3]
  fn(n)
  local best = 1e18
  local r = 0
  for _ = 1, 3 do
    local t0 = now_ns()
    r = fn(n)
    local dt = now_ns() - t0
    if dt < best then best = dt end
  end
  print(string.format("%-6s %12.3f ns  result=%s", name, best, tostring(r)))
end
