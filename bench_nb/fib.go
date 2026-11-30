package main
import ("fmt";"os";"strconv")
func main(){
  n:=int64(32); if len(os.Args)>1 { n,_=strconv.ParseInt(os.Args[1],10,64) }
  var a,b uint64 = 0,1
  for i:=int64(0);i<n;i++ { a,b = b,a+b }
  fmt.Println(a)
}
