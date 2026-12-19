# Azimuth 安裝程式

這裡只放 **Azimuth — Implant Planning** 的安裝程式，沒有 Azimuth 的程式碼。程式與發行版本放在私人的 repo，安裝時要貼一組 token；token 請向提供 Azimuth 給你的人索取。

安裝程式會依序裝好：3D Slicer（Azimuth 測試過的版本，用 Slicer 官方安裝程式）、最新版 Azimuth、需要的 Python 套件、DentalSegmentator 擴充，以及桌面捷徑。不需要系統管理員權限；中途中斷可以再執行一次，已裝好的部分會保留。

## Windows

按 `Win`＋`R`，輸入 `cmd` 後按 Enter，把下面這一行整行貼上，再按 Enter：

```
powershell -NoProfile -ExecutionPolicy Bypass -Command "$f = Join-Path $env:TEMP 'azimuth-install.ps1'; iwr -useb https://raw.githubusercontent.com/Jason920092/Azimuth-releases/main/install.ps1 -OutFile $f; & $f"
```

也可以下載這個 repo（綠色 **Code** 按鈕 → **Download ZIP**），解壓縮後雙擊 `install-windows.bat`。

裝好後，雙擊桌面的 **Azimuth** 開啟。

## Mac（實驗性，尚未在 Mac 上測試過）

打開「終端機」，貼上這一行後按 return：

```
curl -fsSL https://raw.githubusercontent.com/Jason920092/Azimuth-releases/main/install.sh | bash
```

裝好後，從「應用程式」裡的 **Azimuth** 開啟。Mac 沒有 NVIDIA 顯示卡，自動分割只能用 CPU（很慢）或閾值；PDF 報表可能無法產生（HTML 報表可用）。第一次試裝時，請把終端機上的訊息全部留下來，出問題時才好修。

## 檔案

| 檔案 | 用途 |
|---|---|
| `install.ps1` | Windows 安裝程式 |
| `install-windows.bat` | 雙擊就執行同資料夾的 `install.ps1` |
| `install.sh` | Mac 安裝程式（實驗性） |
