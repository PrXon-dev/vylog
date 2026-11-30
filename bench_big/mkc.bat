@echo off
call "D:\Microsoft\VS2022BuildTools\VC\Auxiliary\Build\vcvars64.bat"
cl /nologo /std:c11 /utf-8 /O2 /fp:fast big.c /Fe:big_c.exe
