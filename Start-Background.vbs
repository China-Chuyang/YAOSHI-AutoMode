Option Explicit
Dim shell
Set shell = CreateObject("WScript.Shell")
shell.Run "schtasks.exe /run /tn ""YAOSHI Auto Mode""", 0, False
Set shell = Nothing
