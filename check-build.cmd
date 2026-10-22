@echo off
REM Regression gate: compile every native-code and Java component, then run the
REM server unit tests. Does NOT compile WitcherScript — that only happens in-engine
REM at game launch (see docs/TESTING.md). Run this before committing.
setlocal
cd /d "%~dp0"

set JDK=C:\Users\Kim\.jdks\openjdk-21.0.2\bin
set MSBUILD=C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\MSBuild\Current\Bin\MSBuild.exe
set FAIL=0

echo === [1/5] Client ASI (C++ Release^|x64) ===
"%MSBUILD%" client\MultiplayerClient.vcxproj /p:Configuration=Release /p:Platform=x64 /m /v:minimal /nologo || set FAIL=1

echo.
echo === [2/5] Server (Java) ===
"%JDK%\javac.exe" -d server\out server\src\WitcherServer.java server\src\ClientEndpoint.java server\src\PlayerSession.java server\src\UsernameReservation.java || set FAIL=1

echo.
echo === [3/5] Test bot (Java) ===
"%JDK%\javac.exe" -d server\tools server\tools\WOTestBot.java || set FAIL=1

echo.
echo === [4/5] Server tests (compile) ===
"%JDK%\javac.exe" -d server\tests server\src\WitcherServer.java server\src\ClientEndpoint.java server\src\PlayerSession.java server\src\UsernameReservation.java server\tests\WOServerTest.java || set FAIL=1

echo.
echo === [5/5] Server tests (run) ===
"%JDK%\java.exe" -cp server\tests WOServerTest || set FAIL=1

echo.
if "%FAIL%"=="1" (
  echo BUILD CHECK FAILED
  exit /b 1
) else (
  echo BUILD CHECK PASSED
)
endlocal
