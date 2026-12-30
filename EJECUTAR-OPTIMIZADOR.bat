@echo off
title Optimizador TPV
REM Doble clic en este archivo. El script pide permisos de administrador por si solo.
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Optimizar-TPV.ps1" %*
