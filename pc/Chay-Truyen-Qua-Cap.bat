@echo off
chcp 65001 >nul
title Truyen man hinh sang iPhone qua cap
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ScreenShareCable.ps1" %*
echo.
pause
