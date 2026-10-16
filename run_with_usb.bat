@echo off
setlocal enabledelayedexpansion

echo ---------------------------------------------------
echo GoYo App - USB Forwarding Setup
echo ---------------------------------------------------

:: 1. Find ADB
echo [1/4] Locating ADB...
set ADB_EXE=adb
where !ADB_EXE! >nul 2>nul
if %ERRORLEVEL% NEQ 0 (
    :: Try common paths if not in PATH
    set ADB_EXE="%LOCALAPPDATA%\Android\Sdk\platform-tools\adb.exe"
    if not exist !ADB_EXE! (
        echo [ERROR] adb.exe not found. Please ensure Android SDK is installed.
        echo If it is installed, add "platform-tools" to your PATH.
        pause
        exit /b 1
    )
)
echo Found ADB: !ADB_EXE!

:: 2. Check for connected devices
echo [2/4] Checking for connected Android devices...
!ADB_EXE! devices | findstr /v "List" | findstr "device" >nul
if %ERRORLEVEL% NEQ 0 (
    echo [WARNING] No Android devices found via USB.
    echo Please connect your phone, enable USB Debugging, and authorize this computer.
    echo Waiting for device...
    !ADB_EXE! wait-for-device
)
echo Device detected!

:: 3. Establish reverse tunnel
echo [3/4] Establishing USB tunnel: Phone (localhost:8000) -^> Computer (localhost:8000)
!ADB_EXE! reverse tcp:8000 tcp:8000
if %ERRORLEVEL% NEQ 0 (
    echo [ERROR] Failed to establish tunnel. 
    echo Ensure your phone is connected and USB debugging is on.
    pause
    exit /b %ERRORLEVEL%
)
echo [SUCCESS] Tunnel established! 
echo Phone can now reach backend at http://127.0.0.1:8000

:: 4. Start Backend Server
echo [4/4] Starting Backend Server...

:: Clear port 8000 if in use to avoid [Errno 10048]
for /f "tokens=5" %%a in ('netstat -aon ^| findstr :8000 ^| findstr LISTENING') do (
    echo [INFO] Port 8000 is in use. Terminating process PID %%a...
    taskkill /f /pid %%a >nul 2>&1
)

if not exist backend\dev_sqlite.py (
    echo [ERROR] backend\dev_sqlite.py not found! Are you in the right directory?
    pause
    exit /b 1
)

cd backend

:: dev_sqlite.py, never main.py. main.py calls load_dotenv(), and backend\.env
:: holds the REAL Supabase pooler and R2 bucket, so starting main.py here put
:: a phone on USB in front of production data. dev_sqlite.py blanks those
:: before importing main and refuses to start if either override failed.
:: It honours GOYO_DEV_PORT; pin it to the port the tunnel above forwards.
set GOYO_DEV_PORT=8000
:: Use venv if it exists
if exist venv\Scripts\python.exe (
    echo Using virtual environment...
    venv\Scripts\python.exe dev_sqlite.py
) else (
    echo [WARNING] Virtual environment not found at backend\venv.
    echo Trying global python...
    python dev_sqlite.py
)

pause
