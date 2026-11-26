ETF PORTFOLIO - DEVELOPER TEST SERVER
=====================================

For Windows users: use the portable app instead (desktop/ folder, or the
ETF-Portfolio-Portable.zip download). It needs no Python and no installation.

This folder contains local-server.py, the same local server written in Python,
for testing on any computer (Windows, Mac, Linux) with Python 3:

    python3 local-server.py

It opens http://localhost:8765, fetches live prices, and saves the portfolio to
~/ETF Portfolio/portfolio.json (30 daily backups). Stop it with Ctrl+C.

Do NOT upload this folder to Papaki (it is blocked by .htaccess in case it is).
