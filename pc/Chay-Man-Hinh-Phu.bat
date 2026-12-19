@echo off
rem Tu xin quyen Admin (can de dieu khien driver man hinh ao)
net session >nul 2>&1
if %errorlevel% neq 0 (
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)
chcp 65001 >nul
title iPhone lam man hinh phu (qua cap)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ScreenShareCable.ps1" -VirtualDisplay %*
echo.
pause
