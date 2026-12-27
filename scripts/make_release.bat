@echo off
REM Copyright © 2026 Jaisal E. K.
REM
REM This program is free software: you can redistribute it and/or modify it
REM under the terms of the GNU Affero General Public License as published
REM by the Free Software Foundation, either version 3 of the License, or
REM (at your option) any later version.
REM
REM This program is distributed in the hope that it will be useful,
REM but WITHOUT ANY WARRANTY; without even the implied warranty of
REM MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
REM GNU Affero General Public License for more details.
REM
REM You should have received a copy of the GNU Affero General Public License
REM along with this program. If not, see <https://www.gnu.org/licenses/>.

setlocal EnableDelayedExpansion
echo.
echo Building release archives...
set "VERSION="
for /f "tokens=2 delims==" %%A in ('findstr /c:".version =" ..\build.zig.zon') do (
    set "VAL=%%A"
    set "VAL=!VAL:"=!"
    set "VAL=!VAL:,=!"
    set "VERSION=!VAL: =!"
)
if "!VERSION!"=="" (
    echo ERROR: Could not find version in ..\build.zig.zon
    pause
    exit /b 1
)
echo Version detected: !VERSION!
set "REL_DIR=..\releases"
if not exist "%REL_DIR%" mkdir "%REL_DIR%"
for %%T in (
    "linux-x64"
    "linux-arm64"
    "macos-x64"
    "macos-arm64"
    "windows-x64"
) do (
    set "TARGET=%%~T"
    echo Packaging !TARGET!...
    set "TMP_DIR=%REL_DIR%\tmp_!TARGET!"
    if exist "!TMP_DIR!" rmdir /s /q "!TMP_DIR!"
    mkdir "!TMP_DIR!"
    set "BIN_NAME=rooie"
    set "ARCHIVE_EXT=tar.gz"
    if "!TARGET!"=="windows-x64" (
        set "BIN_NAME=rooie.exe"
        set "ARCHIVE_EXT=zip"
    )
    copy /y "..\zig-out\!TARGET!\!BIN_NAME!" "!TMP_DIR!\!BIN_NAME!" >nul
    if exist "..\NOTICE" copy /y "..\NOTICE" "!TMP_DIR!\NOTICE" >nul
    if exist "..\LICENSE" copy /y "..\LICENSE" "!TMP_DIR!\LICENSE" >nul
    pushd "!TMP_DIR!"
    if "!TARGET!"=="windows-x64" (
        tar -a -cf "..\rooie-v!VERSION!-!TARGET!.zip" *
    ) else (
        tar -czf "..\rooie-v!VERSION!-!TARGET!.tar.gz" *
    )
    popd
    rmdir /s /q "!TMP_DIR!"
)
echo.
echo Releases created successfully in ..\releases\
pause
exit /b 0
