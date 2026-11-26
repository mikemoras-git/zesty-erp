ETF PORTFOLIO - DESKTOP APP (runs on your laptop, not online)
=============================================================

WINDOWS (10 / 11)
  1. Unzip this folder (right-click > Extract All). Don't run it from inside the zip.
  2. Double-click "Install on Windows.bat".
     If a blue "Windows protected your PC" box appears: More info > Run anyway.
  3. It asks where to keep your data. Press Enter for the default
     (C:\Users\<you>\ETF Portfolio), or type another folder, e.g. on your NAS.
  4. Open "ETF Portfolio" from your Desktop or Start menu.
  To remove it: Start menu > "Uninstall ETF Portfolio" (your data is kept).

MAC
  1. Unzip, then drag "ETF Portfolio.app" into your Applications folder.
  2. Open it. The first time macOS blocks unknown apps:
     right-click the app > Open > Open, or
     System Settings > Privacy & Security > "Open Anyway".
  3. If macOS offers to install developer tools / Python, accept, then open again.
  Data is kept in your home folder: ~/ETF Portfolio

HOW IT WORKS
- The app opens in its own window and runs only on this computer.
- Your portfolio is saved automatically to portfolio.json in your data folder.
  A copy of each day's data is kept for 30 days in the "backups" folder.
- The data folder is outside Documents on purpose: Documents is often synced to
  OneDrive / iCloud (online).
- Internet is used only to fetch prices (ticker symbols to Yahoo Finance) and
  exchange rates (ECB). Your portfolio never leaves your computer.
- The app stops by itself a few minutes after you close its window.
- Two laptops, one portfolio: choose the same NAS folder on both.

BACKUPS
- Back up the data folder like your other important files (NAS, encrypted drive).
- You can also use Settings > Export backup inside the app.

If something doesn't start (Windows), send the file
  %TEMP%\etf-portfolio-server.log
