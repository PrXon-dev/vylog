package main
import ("fmt";"os";"strconv")
func main(){
  n:=1000000; if len(os.Args)>1 { n,_=strconv.Atoi(os.Args[1]) }
  f:=make([]byte,n)
  for i:=2;i<n;i++ { f[i]=1 }
  c:=0
  for i:=2;i<n;i++ { if f[i]==1 { for k:=i+i;k<n;k+=i { f[k]=0 }; c++ } }
  fmt.Println(c)
}
