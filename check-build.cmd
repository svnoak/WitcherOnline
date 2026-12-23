@echo off
REM Regression gate: compile the client DLL and the Go server and bot, then run the Go
REM tests. Does NOT compile WitcherScript: that only happens in-engine at game launch
REM (see docs/TESTING.md). Run this before committing.
setlocal
cd /d "%~dp0"

set "MSBUILD=C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\MSBuild\Current\Bin\MSBuild.exe"
set FAIL=0

echo === [1/3] Client ASI (C++ Release x64) ===
"%MSBUILD%" client\MultiplayerClient.vcxproj /p:Configuration=Release /p:Platform=x64 /m /v:minimal /nologo || set FAIL=1

echo.
echo === [2/3] Server and test bot (Go) ===
pushd server
go vet ./... || set FAIL=1
go build -o bin\ . ./testbot || set FAIL=1

echo.
echo === [3/3] Go tests ===
go test ./... || set FAIL=1
popd

echo.
if "%FAIL%"=="1" (
  echo BUILD CHECK FAILED
  exit /b 1
) else (
  echo BUILD CHECK PASSED
)
endlocal
