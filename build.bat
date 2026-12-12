@echo off
rem Double-click to package Maiyatang launcher. Output stays visible for logs.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0build.ps1" -KeepOpen %*
rem Keep the window open on failure so the log is readable.
if errorlevel 1 pause
