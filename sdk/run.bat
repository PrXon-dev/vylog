@echo off
rem 跑一个 .vy 文件，直接传文件名即可
if "%~1"=="" (
  echo usage: run.bat ^<file.vy^>
  exit /b 1
)
"%~dp0bin\vylog.exe" %*
