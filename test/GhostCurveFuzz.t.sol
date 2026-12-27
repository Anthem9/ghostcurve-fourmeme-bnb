// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {MiniTest} from "./utils/MiniTest.sol";
import {GhostCurveEngine} from "../contracts/GhostCurveEngine.sol";
import {GhostCurveTypes as T} from "../contracts/GhostCurveTypes.sol";

/// @title GhostCurveFuzzTest
/// @notice Fuzz invariant tests verifying exact BNB wei conservation, hard Ghost Window supply caps,
///         and uniform clearing price equality across randomized ticket mixes (real + decoy + unrevealed).
contract GhostCurveFuzzTest is MiniTest {
    GhostCurveEngine internal engine;
    address internal feeRecipient = address(0xFEE1);
    address internal creator = address(0xC0DE);

    function setUp() public {
        engine = new GhostCurveEngine(feeRecipient);
    }

    function _makeLaunch(uint16 maxGhostBps, uint16 slashBps) internal returns (uint256) {
        T.LaunchConfig memory cfg = T.LaunchConfig({
            name: "FuzzMeme",
            symbol: "FZZ",
            quoteAsset: address(0),
            virtualQuoteReserve: 5.828084 ether,
            virtualTokenReserve: 1_073_972_389 ether,
            maxSaleTokens: 800_000_000 ether,
            graduationQuote: 17.018 ether,
            commitDuration: 120,
            revealDuration: 60,
            maxGhostSupplyBps: maxGhostBps,
            tradingFeeBps: 100,
            nonRevealSlashBps: slashBps,
            postGhostAntiSniperBps: 300,
            antiSniperBlocks: 15,
            allowDecoyTickets: true,
            tierAmounts: [uint256(0.05 ether), 0.25 ether, 1 ether, 5 ether]
        });
        vm.prank(creator);
        return engine.createGhostLaunch(cfg);
    }

    /// @notice Fuzz Invariant 1: Exact solvency & wei conservation across mixed real, decoy, and unrevealed tickets.
    function testFuzz_WeiConservationAndSupplyCap(
        uint8 t0,
        uint8 t1,
        uint8 t2,
        uint8 t3,
        bool decoy2,
        bool withhold3,
        uint16 capBpsRaw,
        uint16 slashBpsRaw
    ) public {
        uint8[4] memory tiers = [t0 % 4, t1 % 4, t2 % 4, t3 % 4];
        uint16 capBps = uint16(500 + (uint256(capBpsRaw) % 4_501)); // [500, 5000] bps
        uint16 slashBps = uint16(uint256(slashBpsRaw) % 2_001);     // [0, 2000] bps

        uint256 lid = _makeLaunch(capBps, slashBps);
        T.LaunchState memory initL = engine.getLaunch(lid);

        uint256[4] memory ticketIds;
        address[4] memory depositors = [address(0xD001), address(0xD002), address(0xD003), address(0xD004)];
        address[4] memory stealths = [address(0xE001), address(0xE002), address(0xE003), address(0xE004)];

        for (uint256 i = 0; i < 4; ++i) {
            uint256 amt = initL.tierAmounts[tiers[i]];
            vm.deal(depositors[i], amt);
            bool isDecoy = (i == 2 && decoy2);
            bytes32 cm = engine.computeCommitment(lid, tiers[i], stealths[i], stealths[i], 0, isDecoy, bytes32(i + 1));
            vm.prank(depositors[i]);
            ticketIds[i] = engine.commitTicket{value: amt}(lid, tiers[i], cm);
        }

        // Reveal tickets 0, 1, 2 (and optionally 3)
        vm.warp(block.timestamp + 125);
        for (uint256 i = 0; i < 4; ++i) {
            if (i == 3 && withhold3) continue;
            bool isDecoy = (i == 2 && decoy2);
            engine.revealTicket(lid, ticketIds[i], stealths[i], stealths[i], 0, isDecoy, bytes32(i + 1));
        }

        // Settle Ghost Window
        vm.warp(block.timestamp + 65);
        engine.settleGhostWindow(lid);

        // Claim all revealed real tickets and slash ticket 3 if withheld
        for (uint256 i = 0; i < 4; ++i) {
            if (i == 3 && withhold3) {
                engine.slashUnrevealedTicket(lid, ticketIds[i]);
            } else if (!(i == 2 && decoy2)) {
                engine.claimStealthAllocation(lid, ticketIds[i]);
            }
        }

        // Withdraw all pending refunds (stealths, depositors, feeRecipient)
        for (uint256 i = 0; i < 4; ++i) {
            if (engine.pendingRefunds(lid, stealths[i]) > 0) {
                vm.prank(stealths[i]);
                engine.withdrawRefund(lid);
            }
            if (engine.pendingRefunds(lid, depositors[i]) > 0) {
                vm.prank(depositors[i]);
                engine.withdrawRefund(lid);
            }
        }
        if (engine.pendingRefunds(lid, feeRecipient) > 0) {
            vm.prank(feeRecipient);
            engine.withdrawRefund(lid);
        }

        // Verify INVARIANT A: Hard supply ceiling never exceeded
        T.LaunchState memory finalL = engine.getLaunch(lid);
        uint256 maxGhostTokens = (finalL.maxSaleTokens * capBps) / 10_000;
        assertLe(finalL.tokensSold, maxGhostTokens, "Hard Ghost supply cap violated");

        // Verify INVARIANT B: Contract balance >= all accounted liabilities (exact solvency, <= 4 wei ceiling dust)
        (
            uint256 curveReserve,
            uint256 slashedLp,
            uint256 antiSniperLp,
            uint256 pendingRef,
            uint256 unrevealedHeld
        ) = engine.accountedQuoteLiabilities(lid);
        uint256 totalLiabilities = curveReserve + slashedLp + antiSniperLp + pendingRef + unrevealedHeld;
        uint256 bal = address(engine).balance;
        assertGe(bal, totalLiabilities, "Engine must never be insolvent by even 1 wei");
        assertLe(bal - totalLiabilities, 4, "Rounding dust bounded to <= 1 wei per ticket");
    }

    /// @notice Fuzz Invariant 2: Public buy -> immediate sell never extracts free quote from the bonding curve.
    function testFuzz_BondingCurveNoArbitrageRoundTrip(uint96 buyWeiRaw) public {
        uint256 buyWei = 0.01 ether + (uint256(buyWeiRaw) % 10 ether);
        uint256 lid = _makeLaunch(2500, 500);

        vm.warp(block.timestamp + 185);
        engine.settleGhostWindow(lid);
        vm.roll(block.number + 25);

        address trader = address(0x7777);
        vm.deal(trader, buyWei);

        vm.prank(trader);
        uint256 tokens = engine.publicBuy{value: buyWei}(lid, buyWei, 1, trader);
        assertGt(tokens, 0, "Bought positive tokens");

        if (!engine.getLaunch(lid).graduated) {
            vm.prank(trader);
            uint256 quoteBack = engine.publicSell(lid, tokens, 0, trader);
            assertLe(quoteBack, buyWei, "Round-trip buy+sell must NEVER extract positive arbitrage");
        }
    }

    /// @notice Fuzz Invariant 3: Uniform Clearing Price Equality — for ANY pair of tiers & reveal orders,
    ///         effective quote-per-token clearing price is identical within <= 2 wei rounding!
    function testFuzz_UniformClearingPriceEquality(uint8 tierA, uint8 tierB, bool reverseReveal) public {
        uint8 tA = tierA % 4;
        uint8 tB = tierB % 4;
        uint256 lid = _makeLaunch(2500, 500);
        T.LaunchState memory initL = engine.getLaunch(lid);
        uint256 amtA = initL.tierAmounts[tA];
        uint256 amtB = initL.tierAmounts[tB];

        address depA = address(0xA001);
        address depB = address(0xA002);
        address stA = address(0xB001);
        address stB = address(0xB002);
        vm.deal(depA, amtA);
        vm.deal(depB, amtB);

        bytes32 cA = engine.computeCommitment(lid, tA, stA, stA, 0, false, bytes32(uint256(101)));
        bytes32 cB = engine.computeCommitment(lid, tB, stB, stB, 0, false, bytes32(uint256(102)));

        vm.prank(depA);
        uint256 idA = engine.commitTicket{value: amtA}(lid, tA, cA);
        vm.prank(depB);
        uint256 idB = engine.commitTicket{value: amtB}(lid, tB, cB);

        vm.warp(block.timestamp + 125);
        if (reverseReveal) {
            engine.revealTicket(lid, idB, stB, stB, 0, false, bytes32(uint256(102)));
            engine.revealTicket(lid, idA, stA, stA, 0, false, bytes32(uint256(101)));
        } else {
            engine.revealTicket(lid, idA, stA, stA, 0, false, bytes32(uint256(101)));
            engine.revealTicket(lid, idB, stB, stB, 0, false, bytes32(uint256(102)));
        }

        vm.warp(block.timestamp + 65);
        engine.settleGhostWindow(lid);
        engine.claimStealthAllocation(lid, idA);
        engine.claimStealthAllocation(lid, idB);

        uint256 spentA = amtA - engine.pendingRefunds(lid, stA);
        uint256 spentB = amtB - engine.pendingRefunds(lid, stB);
        uint256 tokA = engine.stealthTokenBalances(lid, stA);
        uint256 tokB = engine.stealthTokenBalances(lid, stB);

        uint256 effPriceA = (spentA * 1e18) / tokA;
        uint256 effPriceB = (spentB * 1e18) / tokB;
        uint256 diff = effPriceA > effPriceB ? effPriceA - effPriceB : effPriceB - effPriceA;
        assertLe(diff, 2, "Uniform clearing price MUST be invariant to tier and reveal order");
    }
}
