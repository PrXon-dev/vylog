@echo off
rem 从 ..\src\ 重建 vylog.exe
setlocal
pushd "%~dp0.."
python build.py || goto :err
"%~dp0bin\FASM.EXE" src\vylog_all.asm src\vylog.exe || goto :err
copy /y src\vylog.exe "%~dp0bin\vylog.exe" >nul
echo.
echo rebuilt: sdk\bin\vylog.exe
popd
exit /b 0
:err
echo build failed
popd
exit /b 1
