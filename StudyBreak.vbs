Set WshShell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)

exePath = scriptDir & "\StudyBreak.exe"
If WScript.Arguments.Count = 0 And fso.FileExists(exePath) Then
    ' Fast path: execute compiled binary directly (<30ms, zero console)
    WshShell.Run """" & exePath & """", 1, False
    WScript.Quit
End If

' Script path: launch PowerShell script with window hidden (zero console flash)
' The interpreter is named by its full path so it is not resolved
' through PATH - a bare name can be replaced by anything able to write
' into a PATH folder.
psScript = scriptDir & "\StudyBreak.ps1"
psExe = WshShell.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"
WshShell.Run """" & psExe & """ -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File """ & psScript & """", 0, False
