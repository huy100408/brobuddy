@echo off
rem brobuddy command. The launcher keeps its pre-rename path so existing installs keep working.
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%LOCALAPPDATA%\Jarvis\scripts\jarvis.ps1" %*
