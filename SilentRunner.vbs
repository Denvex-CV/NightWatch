Set WshShell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
psScript = scriptDir & "\IdleMistakeDetector.ps1"

' The interpreter is named by its full path, not found through PATH.
' This runner is launched ELEVATED by the Task Scheduler, and a bare name
' is resolved against whatever PATH the scheduler hands the process - a
' name anything able to write into a PATH folder could replace with a
' program of its own.
psExe = WshShell.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"

' Window style 0 = SW_HIDE (Guarantees zero console window flash)
WshShell.Run """" & psExe & """ -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & psScript & """", 0, False
