@echo off
cd /d "%~dp0"
REM Name sorts before "Kim" so the bot becomes the monster-position authority
REM (lowest username wins), letting the real game be the one that nudges.
"C:\Users\Kim\.jdks\openjdk-21.0.2\bin\java.exe" -cp server\tools WOTestBot 127.0.0.1 40000 AAABot
pause
