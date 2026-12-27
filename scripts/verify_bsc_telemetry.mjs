#!/usr/bin/env node
/**
 * GhostCurve Live Read-Only BSC Four.meme Telemetry Verifier
 * Zero external dependencies. Performs strictly READ-ONLY JSON-RPC queries against public BSC Mainnet RPC.
 * Verifies:
 *   - Four.meme TokenManager2 Proxy (0x5c952063c7fc8610FFDB798152D69F0B9550762b) & ERC-1967 implementation
 *   - Four.meme TokenManagerHelper3 (0xF251F83e40a78868FcfA3FA4599Dad6494E46034) getTokenInfo() & tryBuy()
 *   - Recent live TokenCreate / TokenPurchase / TokenSale log activity
 */

const RPCS = [
  "https://bsc-rpc.publicnode.com",
  "https://bsc-dataseed.bnbchain.org",
  "https://bsc-dataseed1.defibit.io"
];

const TM2 = "0x5c952063c7fc8610FFDB798152D69F0B9550762b";
const HELPER3 = "0xF251F83e40a78868FcfA3FA4599Dad6494E46034";
const ERC1967_IMPL_SLOT = "0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc";
const SAMPLE_BNB_MEME = "0xc221f60670e169dfda74da08ea1214ccc94cffff";
const SAMPLE_USDT_MEME = "0xb0c485684358285304acb8bd9dccdcac5769ffff";

async function rpcCall(url, method, params) {
  const res = await fetch(url, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params })
  });
  const json = await res.json();
  if (json.error) throw new Error(json.error.message || JSON.stringify(json.error));
  return json.result;
}

const padAddr = (a) => a.toLowerCase().replace(/^0x/, "").padStart(64, "0");
const padU256 = (v) => BigInt(v).toString(16).padStart(64, "0");
const readWord = (hex, idx) => BigInt("0x" + hex.slice(2 + idx * 64, 2 + (idx + 1) * 64));
const readAddr = (hex, idx) => "0x" + hex.slice(2 + idx * 64 + 24, 2 + (idx + 1) * 64);

async function main() {
  let activeRpc = null;
  let blockNum = 0;
  let chainId = 0;

  for (const url of RPCS) {
    try {
      chainId = parseInt(await rpcCall(url, "eth_chainId", []), 16);
      blockNum = parseInt(await rpcCall(url, "eth_blockNumber", []), 16);
      activeRpc = url;
      break;
    } catch {
      continue;
    }
  }
  if (!activeRpc) {
    console.error("Failed to reach any public BSC RPC.");
    process.exit(1);
  }

  const implSlot = await rpcCall(activeRpc, "eth_getStorageAt", [TM2, ERC1967_IMPL_SLOT, "latest"]);
  const implAddr = "0x" + implSlot.slice(-40);
  const tm2Bal = BigInt(await rpcCall(activeRpc, "eth_getBalance", [TM2, "latest"]));

  // getTokenInfo(address) selector = 0x1f69565f
  const bnbRaw = await rpcCall(activeRpc, "eth_call", [
    { to: HELPER3, data: "0x1f69565f" + padAddr(SAMPLE_BNB_MEME) },
    "latest"
  ]);
  const usdtRaw = await rpcCall(activeRpc, "eth_call", [
    { to: HELPER3, data: "0x1f69565f" + padAddr(SAMPLE_USDT_MEME) },
    "latest"
  ]);
  // tryBuy(address,uint256,uint256) selector = 0xe21b103a
  const tryBuyRaw = await rpcCall(activeRpc, "eth_call", [
    { to: HELPER3, data: "0xe21b103a" + padAddr(SAMPLE_BNB_MEME) + padU256(0) + padU256(10n ** 18n) },
    "latest"
  ]);

  let logs = [];
  let windowBlocks = 60;
  for (const span of [60, 25, 10]) {
    try {
      logs = await rpcCall(activeRpc, "eth_getLogs", [
        {
          address: TM2,
          fromBlock: "0x" + (blockNum - span).toString(16),
          toBlock: "0x" + blockNum.toString(16)
        }
      ]);
      windowBlocks = span;
      break;
    } catch {
      continue;
    }
  }

  const topics = {
    "0x396d5e902b675b032348d3d2e9517ee8f0c4a926603fbc075d3d282ff00cad20": "TokenCreate",
    "0x7db52723a3b2cdd6164364b3b766e65e540d7be48ffa89582956d8eaebe62942": "TokenPurchase",
    "0x0a5575b3648bae2210cee56bf33254cc1ddfbc7bf637c0af2ac18b14fb1bae19": "TokenSale"
  };
  const counts = { TokenCreate: 0, TokenPurchase: 0, TokenSale: 0 };
  for (const l of logs) {
    const name = topics[l.topics[0]];
    if (name) counts[name] += 1;
  }

  console.log("=== Live Read-Only BSC Mainnet Four.meme Telemetry ===");
  console.log(`RPC Endpoint:         ${activeRpc}`);
  console.log(`Chain ID / Block:     ${chainId} / #${blockNum}`);
  console.log(`TokenManager2 Proxy:  ${TM2}`);
  console.log(`ERC-1967 Impl:        ${implAddr}`);
  console.log(`TokenManager2 TVL:    ${(Number(tm2Bal) / 1e18).toFixed(4)} BNB`);
  console.log(`Last ${windowBlocks} Blocks Logs:  ${logs.length} total (${counts.TokenCreate} TokenCreate, ${counts.TokenPurchase} TokenPurchase, ${counts.TokenSale} TokenSale)`);
  console.log(`Live BNB Meme Curve (${SAMPLE_BNB_MEME}):`);
  console.log(`  version=${readWord(bnbRaw, 0)} feeRate=${readWord(bnbRaw, 4)}bps maxOffers=${Number(readWord(bnbRaw, 8)) / 1e18} maxFunds=${Number(readWord(bnbRaw, 10)) / 1e18} BNB`);
  console.log(`  tryBuy(1.0 BNB) -> ${(Number(readWord(tryBuyRaw, 2)) / 1e18).toLocaleString("en-US", { maximumFractionDigits: 2 })} tokens (fee: ${(Number(readWord(tryBuyRaw, 4)) / 1e18).toFixed(6)} BNB)`);
  console.log(`Live ERC-20 Meme Curve (${SAMPLE_USDT_MEME}):`);
  console.log(`  quote=${readAddr(usdtRaw, 2)} feeRate=${readWord(usdtRaw, 4)}bps maxFunds=${Number(readWord(usdtRaw, 10)) / 1e18} USDT`);
}

main().catch((err) => {
  console.error("Telemetry verification failed:", err.message);
  process.exit(1);
});
