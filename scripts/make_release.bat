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
for %%I in ("%~dp0..") do set "ROOT=%%~fI"
set "ZON_FILE=%ROOT%\build.zig.zon"
if not exist "%ZON_FILE%" (
    echo ERROR: Could not find version in "%ZON_FILE%"
    goto :fail
)
set "VERSION="
for /f "tokens=2 delims==" %%A in ('findstr /c:".version =" "%ZON_FILE%"') do (
    set "VAL=%%A"
    set "VAL=!VAL:"=!"
    set "VAL=!VAL:,=!"
    set "VERSION=!VAL: =!"
)
if "!VERSION!"=="" (
    echo ERROR: Could not find version in "%ZON_FILE%"
    goto :fail
)
echo Version detected: !VERSION!

where tar >nul 2>&1
if errorlevel 1 (
    echo ERROR: Required command not found: tar
    goto :fail
)
where gpg >nul 2>&1
if errorlevel 1 (
    echo ERROR: Required command not found: gpg
    goto :fail
)
where powershell >nul 2>&1
if errorlevel 1 (
    echo ERROR: Required command not found: powershell
    goto :fail
)

for %%T in (
    "linux-x64"
    "linux-arm64"
    "macos-x64"
    "macos-arm64"
    "windows-x64"
) do (
    set "TARGET=%%~T"
    set "BIN_NAME=rooie"
    if "!TARGET!"=="windows-x64" set "BIN_NAME=rooie.exe"
    if not exist "%ROOT%\zig-out\!TARGET!\!BIN_NAME!" (
        echo ERROR: Missing build artifact: "%ROOT%\zig-out\!TARGET!\!BIN_NAME!"
        goto :fail
    )
)

set "REL_DIR=%ROOT%\releases"
if exist "%REL_DIR%" rmdir /s /q "%REL_DIR%"
mkdir "%REL_DIR%"
if errorlevel 1 (
    echo ERROR: Failed to create release directory: "%REL_DIR%"
    goto :fail
)

for %%T in (
    "linux-x64"
    "linux-arm64"
    "macos-x64"
    "macos-arm64"
    "windows-x64"
) do (
    set "TARGET=%%~T"
    echo Packaging !TARGET!...
    set "BIN_NAME=rooie"
    set "ARCHIVE_EXT=tar.gz"
    if "!TARGET!"=="windows-x64" (
        set "BIN_NAME=rooie.exe"
        set "ARCHIVE_EXT=zip"
    )
    set "TMP_DIR=%REL_DIR%\tmp_!TARGET!"
    if exist "!TMP_DIR!" rmdir /s /q "!TMP_DIR!"
    mkdir "!TMP_DIR!"
    copy /y "%ROOT%\zig-out\!TARGET!\!BIN_NAME!" "!TMP_DIR!\!BIN_NAME!" >nul
    if errorlevel 1 (
        echo ERROR: Failed to copy build artifact for !TARGET!
        if exist "!TMP_DIR!" rmdir /s /q "!TMP_DIR!"
        goto :fail
    )
    if exist "%ROOT%\NOTICE" copy /y "%ROOT%\NOTICE" "!TMP_DIR!\NOTICE" >nul
    if exist "%ROOT%\LICENSE" copy /y "%ROOT%\LICENSE" "!TMP_DIR!\LICENSE" >nul
    pushd "!TMP_DIR!"
    if "!TARGET!"=="windows-x64" (
        tar -a -cf "%REL_DIR%\rooie-v!VERSION!-!TARGET!.zip" *
    ) else (
        tar -czf "%REL_DIR%\rooie-v!VERSION!-!TARGET!.tar.gz" *
    )
    set "TAR_EXIT=!ERRORLEVEL!"
    popd
    if not "!TAR_EXIT!"=="0" (
        echo ERROR: tar failed while packaging !TARGET!
        if exist "!TMP_DIR!" rmdir /s /q "!TMP_DIR!"
        goto :fail
    )
    if exist "!TMP_DIR!" rmdir /s /q "!TMP_DIR!"
)

set "ROOIE_RELEASE_DIR=%REL_DIR%"
set "ROOIE_RELEASE_VERSION=!VERSION!"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$rel = $env:ROOIE_RELEASE_DIR; $ver = $env:ROOIE_RELEASE_VERSION; $lines = @(Get-ChildItem -LiteralPath $rel -File | Where-Object { $_.Name -like ('rooie-v' + $ver + '-*') } | Sort-Object Name | ForEach-Object { $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $_.FullName).Hash.ToLowerInvariant(); '{0} *{1}' -f $hash, $_.Name }); if ($lines.Count -ne 5) { Write-Error 'Expected five release archives'; exit 1 }; $content = ($lines -join [string][char]10) + [string][char]10; [IO.File]::WriteAllText((Join-Path $rel 'SHA256SUMS'), $content, (New-Object System.Text.ASCIIEncoding))"
if errorlevel 1 (
    echo ERROR: Failed to generate SHA256SUMS
    goto :fail
)

gpg --batch --yes --detach-sign --output "%REL_DIR%\SHA256SUMS.sig" "%REL_DIR%\SHA256SUMS"
if errorlevel 1 (
    if exist "%REL_DIR%\SHA256SUMS.sig" del /f /q "%REL_DIR%\SHA256SUMS.sig"
    echo ERROR: GPG signing failed for SHA256SUMS
    goto :fail
)
if not exist "%REL_DIR%\SHA256SUMS.sig" (
    echo ERROR: GPG signing did not produce SHA256SUMS.sig
    goto :fail
)

echo.
echo Releases created successfully in "%REL_DIR%"
pause
exit /b 0

:fail
echo.
echo Release packaging failed.
pause
exit /b 1
