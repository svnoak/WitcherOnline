@echo off
cd /d "%~dp0server"
go run ./testbot 127.0.0.1 40000 AAABot
pause
