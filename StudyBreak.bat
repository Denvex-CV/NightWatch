@echo off
title Study Break Signal
:: If compiled fast binary exists and no flags were passed, run it directly (<30ms launch time)
if "%~1"=="" if exist "%~dp0StudyBreak.exe" (
    start "" "%~dp0StudyBreak.exe"
    exit /b
)
:: Otherwise run PowerShell launcher with arguments forwarded
:: The interpreter is named by its full path so it is not resolved
:: through PATH - a bare name can be replaced by anything able to write
:: into a PATH folder.
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0StudyBreak.ps1" %*
