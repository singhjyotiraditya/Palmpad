@echo off
rem Builds Palmpad.exe with the C# compiler that ships with Windows. Nothing to install.
setlocal
cd /d "%~dp0"
set CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe
if not exist build mkdir build
set FONTS=
for %%f in (fonts\*.ttf) do call set FONTS=%%FONTS%% /resource:%%f,%%~nxf
"%CSC%" /nologo /optimize+ /target:winexe /out:build\Palmpad.exe ^
  /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Web.Extensions.dll /r:System.Management.dll /r:Microsoft.CSharp.dll /r:System.Numerics.dll %FONTS% ^
  /r:%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\WPF\UIAutomationClient.dll /r:%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\WPF\UIAutomationTypes.dll /r:%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\WPF\WindowsBase.dll ^
  /resource:..\web\index.html,index.html /resource:..\assets\AppIcon.icns,AppIcon.icns ^
  Palmpad.cs Windows.cs Qr.cs Pairing.cs Apps.cs Display.cs Chrome.cs Secret.cs Preview.cs Update.cs
