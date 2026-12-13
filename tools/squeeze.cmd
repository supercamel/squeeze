@echo off
setlocal
if exist "%~dp0..\squeeze.nut" (
    set "runtime=sqgi"
    set "bin=%~dp0..\build\windows"
    set "gi=%~dp0..\build\windows"
    set "cli=%~dp0..\src\cli.nut"
) else (
    set "runtime=%~dp0sqgi.exe"
    set "bin=%~dp0"
    set "gi=%~dp0..\lib\girepository-1.0"
    set "cli=%~dp0..\share\sqgi\squeeze\src\cli.nut"
)
set "PATH=%bin%;%PATH%"
if defined GI_TYPELIB_PATH set "gi=%gi%;%GI_TYPELIB_PATH%"
set "GI_TYPELIB_PATH=%gi%"
"%runtime%" "%cli%" %*
