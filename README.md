# ECOLA & SUBSIDY PAYROLL LOOKUP — 4th Quarter of 2026

**Schools Division of Escalante City — Personnel Section**  
A lightweight, modern, zero-dependency one-page lookup portal that allows personnel to search their name and immediately view their assigned **Payroll Cluster** and **Payroll Number**, styled with an atmospheric sunset/slate-teal theme, official DepEd & Personnel Section logos, and an independent festive Christmas decorative layer.

---

## Project Structure

```text
ecola-subsidy-payroll-lookup/
├── .gitignore                           # Blocks *.xlsx, secrets, logs & QA screenshots
├── wrangler.jsonc                       # Cloudflare Workers Static Assets config (./public)
├── public/                              # Output directory (publish ONLY this)
│   ├── index.html                       # Single-page portal markup & festive SVG hooks
│   ├── styles.css                       # Base responsive theme & layout styles
│   ├── christmas.css                    # Independent Christmas animations & decorations
│   ├── app.js                           # Real-time autocomplete & lookup controller
│   ├── christmas.js                     # Snowfall canvas, greetings, Santa & snowman timing
│   ├── 404.html                         # Branded, CSP-compliant 404 fallback page
│   ├── robots.txt                       # Disallows indexing of /data/ and /assets/
│   ├── _headers                         # Security headers, CSP, HSTS, COOP/CORP & caching
│   ├── assets/
│   │   ├── sdo-escalante-logo.png       # Official left header logo (256×256 optimized PNG)
│   │   ├── personnel-section-logo.png   # Official right header logo (256×256 optimized PNG)
│   │   └── og-ecola-payroll-christmas.jpg # Official 1200×630 Open Graph / social preview image
│   └── data/
│       └── payroll-data.json            # Sanitized lookup data (name, cluster, payrollNumber only)
├── scripts/
│   ├── build-payroll-data.ps1           # Read-only .xlsx -> sanitized JSON extractor
│   ├── set-site-url.ps1                 # Updates canonical & absolute OG/Twitter HTTPS URLs
│   ├── local-dev-server.ps1             # Pure PowerShell local static preview server
│   └── verify-portal.ps1                # Full data, security, OG, E2E, 9-viewport & screenshot QA
└── README.md
```

The original Excel workbook is **never** modified and **never** placed inside `public/`, so it cannot be downloaded from the deployed website.

---

## Current Dataset Summary

Generated from `Sheet1` (headers on row 1: `NAME`, `PAYROLL CLUSTER`, `PAYROLL NUMBER`; **1,176** employee records, 0 blank/incomplete rows, 0 exact duplicates):

| Payroll Cluster | Employee Count | Payroll Numbers |
| --- | ---: | --- |
| District I | 209 | 1 – 209 |
| District II | 236 | 1 – 236 |
| Kindergarten | 24 | 1 – 24 |
| Newly Hired | 162 | 1 – 162 |
| Non-Teaching | 122 | 1 – 122 |
| Secondary | 423 | 1 – 423 |
| **Total** | **1,176** | |

---

## Key Features

- **Instant autocomplete** as each character is typed (no Enter required).
- **Flexible matching**: first name, middle name/initial, last name, partial names, reversed word order, mixed capitalization, extra spaces, and irregular commas/spacing (`BLORON. ARLENE MAE M`, `CARAMBACAN,MYLEN`, `EVA, J OE-ANN M.`).
- **Diacritic-insensitive**: typing `canete`, `senoron`, `mana`, or `dela pena` matches `CAŃETE`, `SEŇORON`, `MAŇA`, and `DELA PEÑA` while preserving original spelling in displayed results.
- **Zero premature data exposure**: autocomplete shows employee names only until selection. If duplicate identical names ever exist, a subtle cluster disambiguator pill appears so users can pick the correct record.
- **Keyboard & screen-reader accessible**: full `ArrowUp` / `ArrowDown` / `Home` / `End` / `Enter` / `Escape` navigation, WAI-ARIA combobox (`aria-controls="suggestions-listbox"`), focus-reopen, polite live announcements, and `>= 48px` touch targets.
- **Festive Christmas decorative layer**: falling canvas snow, flying Santa & reindeer sleigh, playful running/waving snowman, twinkling garland lights, hanging ornaments/bells, glowing trees, gift boxes, mini wreath, and rotating holiday greetings — strictly `pointer-events: none`, auto-paused when tab is inactive, and `prefers-reduced-motion` compliant.

---

## Updating Payroll Data from a New Excel File

1. Keep the updated `.xlsx` file outside `public/`.
2. Run the extractor script in PowerShell:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\build-payroll-data.ps1 `
  -ExcelPath "C:\path\to\updated-payroll.xlsx"
```

3. Re-deploy the `public/` folder (note `payroll-data.json` uses `Cache-Control: no-cache, must-revalidate` so returning visitors see fresh updates immediately).

---

## Local Preview & Verification

```powershell
# Start local preview server (serves ONLY public/)
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\local-dev-server.ps1 -Port 8080

# Run full automated QA & 9-viewport audit
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\verify-portal.ps1
```

---

## Deployment to GitHub & Cloudflare Pages

This project is **pure Vanilla HTML, CSS, and JavaScript** — no build step, no `package.json`, no Node.js framework.

### 1. Commit & Push to GitHub

```powershell
cd ecola-subsidy-payroll-lookup
git init -b main
git add .
git status   # Confirm NO *.xlsx, *.csv, .env, or .qa-screenshots/ appear
git commit -m "Production release: ECOLA & SUBSIDY PAYROLL LOOKUP (Q4 2026)"
git remote add origin https://github.com/<your-account>/<your-repo>.git
git push -u origin main
```

### 2. Deploy on Cloudflare Workers (Static Assets — Recommended)

1. Go to **Cloudflare Dashboard → Workers & Pages → Create → Continue with GitHub**.
2. Select your GitHub repository and branch (`main`).
3. Use these settings:
   - **Project / Worker name:** `ecola-subsidy-payroll-lookup` *(if you choose a different name, update `"name"` in `wrangler.jsonc` to match)*
   - **Build command:** *(leave blank)*
   - **Deploy command:** `npx wrangler deploy`
   - **Root directory:** `/`
4. Click **Save and Deploy**. Wrangler reads `wrangler.jsonc`, publishes `./public`, honors `public/_headers`, and serves `public/404.html` on missing routes.

*(Alternatively, for classic **Cloudflare Pages**, use Framework preset: `None`, Build command: blank, Build output directory: `public`, Root directory: `/`.)*

### 3. Post-Deployment Verification Checklist

1. **Verify HTTPS / SSL**: Confirm `https://<domain>/` loads with a valid TLS certificate and redirects HTTP → HTTPS.
2. **Verify Security & Caching Headers**: Inspect response headers for CSP, HSTS, `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, `Cross-Origin-Opener-Policy: same-origin`, `Cross-Origin-Resource-Policy: same-origin` (and `cross-origin` on `/assets/og-ecola-payroll-christmas.jpg`), plus `X-Robots-Tag: noindex, nofollow` on `/data/payroll-data.json`.
3. **Verify Assets & Zero 404s**: Open DevTools → Network, hard-refresh (`Ctrl+Shift+R`), confirm HTTP `200 OK` on HTML, CSS, JS, both logos, and `payroll-data.json`, and zero console errors.
4. **Verify Live Lookup & Refresh**: Test searches on desktop and a real mobile phone (iOS/Android), confirm accurate cluster/number display, test `Clear Search`, and refresh the page.
5. **Verify Missing Route Handling**: Visit `https://<domain>/nested/does-not-exist` and confirm the styled `404.html` page displays cleanly.
6. **Set Final Canonical URL & Verify Social Previews (Facebook / Messenger / X)**:
   - If your deployed domain differs from `https://ecola-subsidy-payroll-lookup.pages.dev/`, run:
     ```powershell
     powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\set-site-url.ps1 -SiteUrl "https://your-live-domain"
     ```
     commit, and push so Cloudflare Pages redeploys automatically.
   - Open `https://your-live-domain/assets/og-ecola-payroll-christmas.jpg` directly in a browser to confirm it loads publicly as `1200 × 630` JPEG.
   - Paste `https://your-live-domain/` into the **Facebook Sharing Debugger** (`https://developers.facebook.com/tools/debug/`), click **Debug**, then **Scrape Again** to clear any cached preview and verify the title, description, and Christmas OG banner appear cleanly.
7. **Confirm Public Disclosure Authorization**: Ensure the **Schools Division of Escalante City – Personnel Section** formally authorizes public (no-login) display of employee names paired with payroll numbers in alignment with the Data Privacy Act of 2012 (RA 10173).
   - *Tip for mitigating bulk scraping*: Because `payroll-data.json` is static, anyone can fetch it directly. If stronger access control or anti-scraping protection is desired later, serve lookups through a rate-limited serverless API (e.g., Cloudflare Worker) or protect the portal behind Cloudflare Access / a division-issued PIN.
