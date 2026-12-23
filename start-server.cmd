@echo off
cd /d "%~dp0server"
go run . -dir . %*
pause
