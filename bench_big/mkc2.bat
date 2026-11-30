@echo off
call "D:\Microsoft\VS2022BuildTools\VC\Auxiliary\Build\vcvars64.bat"
cl /nologo /std:c11 /utf-8 /O2 /arch:AVX2 /fp:fast /c big.c /Fobig_avx.obj
dumpbin /nologo /disasm big_avx.obj > avx.txt
findstr /C:"ymm" avx.txt > /dev/null && echo HAS_AVX || echo NO_AVX
findstr /C:"movnt" avx.txt > /dev/null && echo HAS_NT || echo NO_NT
