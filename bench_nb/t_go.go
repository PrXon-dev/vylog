package main
import ("fmt";"os";"strconv";"time")
func nsieve(n int) int {
  f:=make([]byte,n)
  for i:=2;i<n;i++ { f[i]=1 }
  c:=0
  for i:=2;i<n;i++ { if f[i]==1 { for k:=i+i;k<n;k+=i { f[k]=0 }; c++ } }
  return c
}
func fib(n int64) uint64 {
  var a,b uint64 = 0,1
  for i:=int64(0);i<n;i++ { a,b = b,a+b }
  return a
}
func main(){
  which:=os.Args[1]; p,_:=strconv.ParseInt(os.Args[2],10,64); reps:=7
  if len(os.Args)>3 { reps,_=strconv.Atoi(os.Args[3]) }
  var best time.Duration = 1<<62
  var out uint64
  for r:=0;r<reps;r++ {
    t0:=time.Now()
    if which=="nsieve" { out=uint64(nsieve(int(p))) } else { out=fib(p) }
    d:=time.Since(t0); if d<best { best=d }
  }
  fmt.Printf("result=%d  kernel=%.3f ms\n",out,float64(best.Nanoseconds())/1e6)
}
