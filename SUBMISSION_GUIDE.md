# GhostCurve — HackQuest Track 2728 Submission Guide

> **Status:** Ready for Coordinator Publishing (Zero external writes, zero pushes, zero submissions executed by worker).

---

## 1. Exact HackQuest & Partner Track Metadata

- **Hackathon:** BNB Privacy Hackathon (HackQuest)
- **Hackathon URL:** `https://www.hackquest.io/hackathons/BNB-Privacy-Hackathon`
- **Track ID:** `2728`
- **Custom Track UUID:** `4947fb20-6acd-417b-b0e1-9dc62507bae2`
- **Exact Track Name:** `Four.meme — Private Moves, Public Memes`
- **Prize Pool:** `$5,000 USD` (`1st: $3,000 USD`, `2nd: $2,000 USD`)
- **Deadline:** `2027-01-15T23:59:00Z`
- **Partner Submission Form (from Track 2728 brief):** `https://forms.gle/PHLkDp7UPaMd7tog8`
- **Simulation Policy:** Explicitly allows clearly labelled simulations & synthetic/test assets with ZERO mainnet deployment required.

---

## 2. All 4 Required HackQuest Submission Links (Coordinator Fill-In)

1. **Project codebase (GitHub repo):** `https://github.com/<ORG_OR_USER>/ghostcurve-fourmeme` *(push local `main` branch here)*
2. **App website (GitHub Pages from `docs/`):** `https://<ORG_OR_USER>.github.io/ghostcurve-fourmeme/` *(zero-CDN `docs/index.html`)*
3. **X post introducing the product:** `https://x.com/<HANDLE>/status/<TWEET_ID>` *(copy exact post below)*
4. **Video pitch (85s–120s screen recording):** `https://youtu.be/<VIDEO_ID>` *(follow exact 85s storyboard below)*

---

## 3. Ready-to-Post X / Twitter Copy (<= 230 Characters)

> **Exact character count: 212 characters**

```text
Meet GhostCurve for @four_meme_ & @openfour_dev on @BNBCHAIN: sealed fixed-tier + decoy commit-reveal bonding curves, gasless EIP-712 stealth delivery & 0-wei sniper edge. Private moves, public memes! #BNBPrivacy
```

---

## 4. 85-Second Demo Video Storyboard

| Time | Screen / Action | Narration / Proof Point |
| :--- | :--- | :--- |
| **0:00–0:12** | Open `docs/index.html` Banner & Tab 2 (**Live BSC Four.meme Telemetry**), click **Query Live BSC RPC Now**. | "Four.meme's TokenManager2 holds over 5,466 BNB on BSC, but every public launch gets block-0 sniped and copytraded. GhostCurve brings Private Moves to Public Memes on BNB Chain." |
| **0:12–0:32** | Switch to Tab 1 (**Ghost Launch & Anti-Sniper Simulator**). Click **Load Realistic 6-Ticket Launch Battle**. Point to the sealed Keccak-256 commitments, fixed tiers (`S/M/L/XL`), Decoy Chaff ticket, and `[SEALED]` stealth recipients. | "During the Ghost Window, direct sniping reverts. Buyers submit fixed-denomination tickets with Keccak-256 commitments, decoy chaff that hides true demand, and EIP-5564 stealth recipients revealed gaslessly via EIP-712 relayers." |
| **0:32–0:50** | Highlight the **Bonding Curve Canvas** (red dashed sniper spike vs. emerald flat uniform clearing band) and **Conservation Ledger** (`EXACT 0 WEI DRIFT`). | "All real tickets settle in one atomic bonding-curve sweep at the exact same uniform clearing price — 0-wei reveal-order edge — hard-capped at 25% supply, while unrevealed griefers are slashed 5% directly into LP depth." |
| **0:50–1:05** | Click Tab 3 (**Threat Model & Privacy Matrix**) and Tab 4 (**OpenFour Hub & Boost Schema**). Edit `maxGhostSupplyBps` and show live ABI encoding + `module.trade.ghost_curve`. | "GhostCurve plugs straight into OpenFour Hub & Boost via `IOpenFourTradeModule`, `IOpenFourCustomDataModule`, and `IOpenFourModuleSchema` — supporting both BNB memes and 4Stock to bStock SIH Stock Memes." |
| **1:05–1:25** | Click Tab 5 (**Stealth Club Selective Disclosure**) → **Generate & Verify** → **Test Nullifier Replay Attack**. Flash terminal running `forge test -vv` (18/18 PASS, 768 fuzz runs) & `stealth_crypto_test.mjs` (6/6 PASS). | "Stealth holders can even prove whale-club eligibility with Merkle proofs and single-use nullifiers without doxxing their primary wallet. 18 Foundry tests, 768 fuzz runs, 6 crypto parity checks — 100% open source on BNB Chain." |

---

## 5. Short HackQuest Project Description (Copy-Paste)

**Tagline:** Anti-sniper sealed-launch, decoy commit-reveal & uniform-clearing bonding-curve engine for Four.meme memecoins and 4Stock assets on BNB Chain.

**Summary:**
GhostCurve brings "Private Moves, Public Memes" to Four.meme and OpenFour on BNB Smart Chain. During a configurable Ghost Window at launch, direct mempool sniping is blocked by an authentic OpenFour `IOpenFourTradeModule` (`module.trade.ghost_curve`). Traders instead submit fixed-denomination (`S/M/L/XL`) Keccak-256 commitments containing EIP-5564 stealth recipients, optional indistinguishable decoy chaff tickets, and an ephemeral `revealSigner` for gasless EIP-712 relayer delivery — eliminating primary-wallet gas-funding graph linkage and odd-amount fingerprinting. After the reveal window closes, all real tickets clear in a single atomic constant-product bonding-curve sweep (calibrated to live BSC Four.meme `TokenManager2` math within `< 0.05%`) at an identical uniform clearing price (0-wei reveal-order advantage), enforcing a publicly auditable `maxGhostSupplyBps` cap against insider bundling while slashing unrevealed griefers directly into LP depth. Supports both native BNB memecoins and ERC-20 **4Stock** Stock Memes (`onMigrate` SIH cutover hooks), plus Merkle-nullifier selective-disclosure proofs for token-gated holder clubs. Verified with 18 Foundry tests (including 8 adversarial attack tests and 768 fuzz runs), 6 zero-dependency Node.js cryptographic parity checks, and live read-only BSC mainnet telemetry.

---

## 6. Coordinator Publishing Steps

1. Create a new public GitHub repository (e.g., `ghostcurve-fourmeme`).
2. Add remote and push this pre-committed local repo (`git remote add origin <URL> && git push -u origin main`).
3. Enable GitHub Pages from branch `main`, folder `/docs` so `docs/index.html` serves as the live App Website.
4. Post the verified 217-char X copy above (attach a screenshot of Tab 1's bonding-curve comparison).
5. Record the 85s demo video following Section 4 and upload to YouTube/Loom.
6. Submit all 4 links on HackQuest under Track 2728 (`Four.meme — Private Moves, Public Memes`) AND complete the partner form at `https://forms.gle/PHLkDp7UPaMd7tog8`.
