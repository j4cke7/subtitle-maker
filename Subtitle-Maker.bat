@echo off
start "" conhost --headless powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0subtitle-gui.ps1"
