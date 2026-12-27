// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title GhostCurveTypes
/// @notice Data structures, fixed-denomination tiers, and custom errors for GhostCurve.
library GhostCurveTypes {
    uint256 internal constant BPS_DENOMINATOR = 10_000;
    uint256 internal constant MAX_GHOST_SUPPLY_BPS = 5_000; // Hard cap: max 50% of sale supply in Ghost Window
    uint256 internal constant MAX_TRADING_FEE_BPS = 500;    // Hard cap: max 5% trading fee
    uint256 internal constant MAX_SLASH_BPS = 2_000;        // Hard cap: max 20% non-reveal griefing slash
    uint256 internal constant MAX_RELAYER_FEE_BPS = 200;    // Hard cap: max 2% relayer fee

    enum TicketStatus {
        None,
        Committed,
        Revealed,
        DecoyRefunded,
        SlippageRefunded,
        Claimed,
        Slashed
    }

    struct LaunchConfig {
        string name;
        string symbol;
        address quoteAsset;          // address(0) = native BNB; non-zero = 4Stock / USDT ERC-20
        uint256 virtualQuoteReserve; // Calibrated to Four.meme TokenManager2 (~5.828 BNB or ~3424.8 USDT)
        uint256 virtualTokenReserve; // Calibrated to Four.meme TokenManager2 (~1,073,972,389e18)
        uint256 maxSaleTokens;       // Standard Four.meme bonding supply: 800,000,000e18
        uint256 graduationQuote;     // Standard Four.meme cap: 17.018e18 BNB or 10,000e18 USDT/4Stock
        uint64 commitDuration;       // Sealed commit phase length in seconds
        uint64 revealDuration;       // Reveal phase length in seconds
        uint16 maxGhostSupplyBps;    // Public auditable cap on Ghost Window allocation (e.g. 2500 = 25%)
        uint16 tradingFeeBps;        // Protocol/creator fee (100 = 1.00% matching TokenManager2)
        uint16 nonRevealSlashBps;    // Griefing slash on unrevealed commits -> 100% to LP reserve
        uint16 postGhostAntiSniperBps; // Initial decaying surcharge after Ghost Window settles
        uint32 antiSniperBlocks;     // Blocks over which post-Ghost anti-sniper surcharge decays to 0
        bool allowDecoyTickets;      // Enables fixed-denomination decoy chaff tickets
        uint256[4] tierAmounts;      // Fixed-denomination buckets [S, M, L, XL] to defeat amount-graphing
    }

    struct LaunchState {
        address creator;
        address quoteAsset;
        string name;
        string symbol;
        uint256 virtualQuoteReserve;
        uint256 virtualTokenReserve;
        uint256 maxSaleTokens;
        uint256 tokensSold;
        uint256 graduationQuote;
        uint256 fundsRaised;
        uint64 commitStart;
        uint64 commitEnd;
        uint64 revealEnd;
        uint64 settledBlock;
        uint16 maxGhostSupplyBps;
        uint16 tradingFeeBps;
        uint16 nonRevealSlashBps;
        uint16 postGhostAntiSniperBps;
        uint32 antiSniperBlocks;
        bool allowDecoyTickets;
        bool settled;
        bool graduated;
        uint256[4] tierAmounts;
        uint256 ticketCount;
        uint256 revealedRealCount;
        uint256 revealedDecoyCount;
        uint256 unrevealedCount;
        uint256 totalCommittedQuote;
        uint256 totalRevealedRealNetQuote;
        uint256 batchAcceptedGrossQuote;
        uint256 batchCurveQuote;
        uint256 batchTokensOut;
        uint256 uniformClearingPrice; // Quote wei per 1e18 tokens
        uint256 protocolFeesAccrued;
        uint256 slashedToLpReserve;
        uint256 antiSniperFeesToLp;
    }

    struct Ticket {
        address depositor;
        uint8 tierId;
        uint256 depositAmount;
        bytes32 commitment;
        TicketStatus status;
        bool isDecoy;
        address stealthRecipient;
        address revealSigner;
        uint256 minTokensOut;
        uint256 netDepositAfterRelayer;
    }

    error InvalidConfig();
    error LaunchNotFound();
    error NotInCommitPhase();
    error NotInRevealPhase();
    error RevealPhaseNotEnded();
    error AlreadySettled();
    error NotSettled();
    error AlreadyGraduated();
    error InvalidTier();
    error InvalidDepositAmount();
    error InvalidCommitment();
    error InvalidStealthRecipient();
    error DecoysDisabled();
    error InvalidTicketStatus();
    error RelayerDeadlineExpired();
    error RelayerFeeTooHigh();
    error InvalidRelayerSignature();
    error SlippageExceeded();
    error ZeroAmount();
    error InsufficientStealthBalance();
    error NothingToWithdraw();
    error TransferFailed();
    error Reentrancy();
    error InvalidClubProof();
    error ClubNullifierAlreadyUsed();
}
