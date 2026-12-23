@echo off
REM Solo test of the guest side of a fight: the bot hosts the lobby and leads the party.
REM In game: open the console and run  wojoin 127.0.0.1
REM Then type here: lead   (see "Guest fight checklist" in docs/TESTING.md)
cd /d "%~dp0server"
start "WO server" cmd /k go run . -dir . -lobby "Bot lobby" -host AAABot
go run ./testbot 127.0.0.1 40000 AAABot
pause
