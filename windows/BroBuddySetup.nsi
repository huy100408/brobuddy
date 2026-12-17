; BroBuddy Windows installer (web installer, per-user, no admin needed).
; Build on any machine with NSIS (Mac: brew install makensis): makensis windows/BroBuddySetup.nsi
; Output: windows/BroBuddy-Setup.exe (~60 KB, downloads BroBuddy on install).
; ASCII only: Windows PowerShell 5.1 misreads anything else.
; The install folder ($LOCALAPPDATA\Jarvis), the launcher (scripts\jarvis.ps1) and the
; Apps-list registry key keep their pre-rename names so existing installs update in place.

!include "MUI2.nsh"
!include "LogicLib.nsh"

Name "BroBuddy"
OutFile "BroBuddy-Setup.exe"
Unicode True
InstallDir "$LOCALAPPDATA\BroBuddyInstaller"
RequestExecutionLevel user
ShowInstDetails show

!define SITE "https://huy100408.github.io/jarvis-install"
!define APPDIR "$LOCALAPPDATA\Jarvis"
!define UNINSTKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\Jarvis"
; BroBuddy.ico is written next to this file by scripts/build_release.py from the logo.
!define MUI_ICON "BroBuddy.ico"
!define MUI_UNICON "BroBuddy.ico"

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_LICENSE "BroBuddyLicense.txt"
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_LANGUAGE "English"

Section "Install BroBuddy" SecInstall
  DetailPrint "Downloading the BroBuddy installer..."
  nsExec::ExecToLog 'powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "irm ${SITE}/install.ps1 | iex"'
  Pop $0
  ${If} $0 != 0
    MessageBox MB_ICONSTOP "BroBuddy could not be installed. Check your internet connection and try again."
    Abort
  ${EndIf}
  WriteUninstaller "${APPDIR}\Uninstall-BroBuddy.exe"
  WriteRegStr HKCU "${UNINSTKEY}" "DisplayName" "BroBuddy"
  WriteRegStr HKCU "${UNINSTKEY}" "DisplayVersion" "1"
  WriteRegStr HKCU "${UNINSTKEY}" "Publisher" "BroBuddy"
  WriteRegStr HKCU "${UNINSTKEY}" "UninstallString" "${APPDIR}\Uninstall-BroBuddy.exe"
  WriteRegStr HKCU "${UNINSTKEY}" "InstallLocation" "${APPDIR}"
  WriteRegDWORD HKCU "${UNINSTKEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINSTKEY}" "NoRepair" 1
SectionEnd

Section "Uninstall"
  ; $1 = extra uninstaller option. Default (and silent /S): remove everything.
  StrCpy $1 ""
  MessageBox MB_YESNO|MB_ICONQUESTION "Also delete your BroBuddy settings and saved keys?$\r$\n$\r$\nChoose No to keep them for a later reinstall." /SD IDYES IDYES +2
  StrCpy $1 " -KeepData"
  DetailPrint "Removing BroBuddy..."
  nsExec::ExecToLog 'powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "& { $$u = Join-Path $$env:LOCALAPPDATA $\'Jarvis\uninstall.ps1$\'; $$p = Join-Path $$env:LOCALAPPDATA $\'Jarvis\scripts\jarvis.ps1$\'; if (Test-Path $$u) { & $$u -Yes$1 } elseif (Test-Path $$p) { & $$p uninstall } }"'
  Pop $0
  ; Program files go either way; settings stay unless the user chose to delete them.
  RMDir /r "${APPDIR}"
  RMDir /r "$LOCALAPPDATA\Jarvis-logs"
  RMDir /r "${APPDIR}.previous"
  RMDir /r "$LOCALAPPDATA\BroBuddyInstaller"
  RMDir /r "$LOCALAPPDATA\JarvisInstaller"
  Delete "$DESKTOP\BroBuddy.lnk"
  Delete "$SMPROGRAMS\BroBuddy.lnk"
  Delete "$DESKTOP\Jarvis.lnk"
  Delete "$SMPROGRAMS\Jarvis.lnk"
  Delete "$LOCALAPPDATA\Microsoft\WindowsApps\brobuddy.cmd"
  Delete "$LOCALAPPDATA\Microsoft\WindowsApps\jarvis.cmd"
  DeleteRegKey HKCU "${UNINSTKEY}"
SectionEnd
