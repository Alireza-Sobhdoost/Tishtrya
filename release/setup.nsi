; Copyright 2026 Alireza Sobhdoost
; SPDX-License-Identifier: Apache-2.0
; The installer for Windows.  release/package.zig starts makensis with
;   VERSION, BUILT (folder with our programs), OUT, and TOOLS (made by release/tools.zig).
; Without TOOLS it makes the light installer, for people who have GHDL, Yosys and Zig.  It
; leaves the ones alone that the large installer brought before.
;
; It installs for one person, so it needs no administrator, and it changes nothing of other
; programs: GHDL, Yosys and Zig go into our own folder, where Tishtrya looks first.
Unicode true
SetCompressor /SOLID lzma
!include MUI2.nsh
!include FileFunc.nsh
!include WinVer.nsh
!include x64.nsh

!define UNINSTALL "Software\Microsoft\Windows\CurrentVersion\Uninstall\Tishtrya"
Name "Tishtrya"
OutFile "${OUT}"
RequestExecutionLevel user
InstallDir "$LOCALAPPDATA\Programs\Tishtrya"
InstallDirRegKey HKCU "${UNINSTALL}" "InstallLocation"
BrandingText "Tishtrya ${VERSION}"
VIProductVersion "${VERSION}.0"
VIAddVersionKey ProductName "Tishtrya"
VIAddVersionKey FileDescription "Installs Tishtrya, a virtual FPGA board"
VIAddVersionKey FileVersion "${VERSION}"
VIAddVersionKey LegalCopyright "Copyright 2026 Alireza Sobhdoost"

!define MUI_ICON "..\assets\tishtrya.ico"
!define MUI_UNICON "..\assets\tishtrya.ico"
!define MUI_ABORTWARNING
!define MUI_COMPONENTSPAGE_SMALLDESC
!define MUI_WELCOMEPAGE_TITLE "Tishtrya ${VERSION}"
!ifdef TOOLS
!define MUI_WELCOMEPAGE_TEXT "A virtual FPGA board: write VHDL and see it run.$\r$\n$\r$\nThis also installs what Tishtrya needs to read VHDL: GHDL, Yosys and Zig. You need no internet for it, and versions that you already have stay as they are.$\r$\n$\r$\nIf Tishtrya is open, please close it first."
!else
!define MUI_WELCOMEPAGE_TEXT "A virtual FPGA board: write VHDL and see it run.$\r$\n$\r$\nThis is the light installer. To read VHDL, Tishtrya also needs GHDL, Yosys and Zig on this computer. If you do not have them, take the other installer: it brings them.$\r$\n$\r$\nIf Tishtrya is open, please close it first."
!endif
!define MUI_FINISHPAGE_RUN "$INSTDIR\tishtrya-window.exe"
!define MUI_FINISHPAGE_RUN_TEXT "Open Tishtrya"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_LICENSE "..\LICENSE"
!insertmacro MUI_PAGE_COMPONENTS
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Function .onInit
  ${IfNot} ${RunningX64}
  ${OrIfNot} ${AtLeastWin10}
    MessageBox MB_ICONSTOP "Tishtrya needs a 64-bit Windows 10 or newer." /SD IDOK
    Abort
  ${EndIf}
FunctionEnd

; Only what we put there, whatever folder the person chose.
!macro RemoveOurFiles
  Delete "$INSTDIR\tishtrya.exe"
  Delete "$INSTDIR\tishtrya-window.exe"
  Delete "$INSTDIR\LICENSE.txt"
  Delete "$INSTDIR\licenses.txt"
  Delete "$INSTDIR\usage.md"
!macroend
!macro RemoveTools
  RMDir /r "$INSTDIR\tools\ghdl"
  RMDir /r "$INSTDIR\tools\yosys"
  RMDir /r "$INSTDIR\tools\zig"
!macroend

Section "Tishtrya" part_app
  SectionIn RO
  !insertmacro RemoveOurFiles
  SetOutPath "$INSTDIR"
  File "${BUILT}\tishtrya.exe"
  File "${BUILT}\tishtrya-window.exe"
  File "${BUILT}\path.exe"
  File /oname=LICENSE.txt "..\LICENSE"
  File "licenses.txt"
  File "..\doc\usage.md"
  CreateShortcut "$SMPROGRAMS\Tishtrya.lnk" "$INSTDIR\tishtrya-window.exe"
  WriteUninstaller "$INSTDIR\uninstall.exe"
  WriteRegStr HKCU "${UNINSTALL}" "DisplayName" "Tishtrya"
  WriteRegStr HKCU "${UNINSTALL}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINSTALL}" "DisplayIcon" "$INSTDIR\tishtrya-window.exe"
  WriteRegStr HKCU "${UNINSTALL}" "Publisher" "Alireza Sobhdoost"
  WriteRegStr HKCU "${UNINSTALL}" "URLInfoAbout" "https://github.com/Alireza-Sobhdoost/Tishtrya"
  WriteRegStr HKCU "${UNINSTALL}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINSTALL}" "UninstallString" '"$INSTDIR\uninstall.exe"'
  WriteRegStr HKCU "${UNINSTALL}" "QuietUninstallString" '"$INSTDIR\uninstall.exe" /S'
  WriteRegDWORD HKCU "${UNINSTALL}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINSTALL}" "NoRepair" 1
SectionEnd

!ifdef TOOLS
Section "GHDL, Yosys and Zig" part_tools
  !insertmacro RemoveTools
  SetOutPath "$INSTDIR\tools"
  File /r "${TOOLS}\ghdl"
  File /r "${TOOLS}\yosys"
  File /r "${TOOLS}\zig"
SectionEnd
!endif

Section "Icon on the desktop" part_desktop
  SetOutPath "$INSTDIR"
  CreateShortcut "$DESKTOP\Tishtrya.lnk" "$INSTDIR\tishtrya-window.exe"
SectionEnd

Section "The command tishtrya in terminals" part_terminal
  nsExec::Exec '"$INSTDIR\path.exe" add "$INSTDIR"'
  Pop $0
  ${If} $0 != 0
    DetailPrint "The folder could not be put on PATH."
  ${EndIf}
SectionEnd

Section "-size"
  ${GetSize} "$INSTDIR" "/S=0K" $0 $1 $2
  IntFmt $0 "0x%08X" $0
  WriteRegDWORD HKCU "${UNINSTALL}" "EstimatedSize" "$0"
SectionEnd

!insertmacro MUI_FUNCTION_DESCRIPTION_BEGIN
  !insertmacro MUI_DESCRIPTION_TEXT ${part_app} "The window and the command line."
!ifdef TOOLS
  !insertmacro MUI_DESCRIPTION_TEXT ${part_tools} "Needed to read VHDL. Leave it out only if you have all three and choose them in the settings."
!endif
  !insertmacro MUI_DESCRIPTION_TEXT ${part_desktop} "A shortcut to the window."
  !insertmacro MUI_DESCRIPTION_TEXT ${part_terminal} "Also for AI agents: they start Tishtrya with this command."
!insertmacro MUI_FUNCTION_DESCRIPTION_END

; Projects, boards and settings of the person stay.
Section "Uninstall"
  nsExec::Exec '"$INSTDIR\path.exe" remove "$INSTDIR"'
  Pop $0
  !insertmacro RemoveOurFiles
  !insertmacro RemoveTools
  Delete "$INSTDIR\path.exe"
  Delete "$INSTDIR\uninstall.exe"
  RMDir "$INSTDIR\tools"
  RMDir "$INSTDIR"
  Delete "$SMPROGRAMS\Tishtrya.lnk"
  Delete "$DESKTOP\Tishtrya.lnk"
  DeleteRegKey HKCU "${UNINSTALL}"
SectionEnd
