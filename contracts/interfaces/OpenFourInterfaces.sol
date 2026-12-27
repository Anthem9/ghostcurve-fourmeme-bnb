// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title OpenFourInterfaces
/// @notice Authentic OpenFour Launchpad OS module interfaces aligned with Four.meme's
///         public `four-meme-community/openfour-docs` specification (MIT licensed).
/// @dev Allows GhostCurve modules to plug directly into OpenFour Hub & OpenFour Boost
///      presets with auto-rendered UI parameter forms via `IOpenFourModuleSchema`.

struct ParamDescriptor {
    string name;
    string abiType;
    uint8 decimals;
    bool optional;
    string title;
    string defaultValue;
    string hint;
    string minValue;
    string maxValue;
}

struct ModuleEncodeSchema {
    string kind; // "curve" | "trade" | "migrate" | "customData"
    uint8 version;
    ParamDescriptor[] params;
}

library OpenFourTypes {
    error TradeNotAllowed();

    enum Phase {
        Created,
        Trading,
        MigratePending,
        Migrated,
        Terminal,
        SoldOut
    }

    struct FeeTier {
        address recipient;
        uint16 bps;
    }

    struct TradeContext {
        address token;
        address trader;
        uint256 amount;
        bool isBuy;
        uint256 timestamp;
        uint256 blockNumber;
        uint256 remainingForSale;
        uint256 totalRaised;
        uint256 curveQuote;
        bytes proof;
    }

    struct TradeResult {
        bool allowed;
        uint256 minAmount;
        uint256 maxAmount;
        FeeTier[] fees;
        bytes revertData;
    }

    struct TradeHookContext {
        address token;
        address trader;
        uint256 requestedAmount;
        uint256 executedAmount;
        bool isBuy;
        uint256 timestamp;
        uint256 blockNumber;
        uint256 curveQuote;
        uint256 traderQuote;
        bytes proof;
    }

    struct MigrateHookContext {
        address vault;
        address token;
        address quoteAsset;
        address creator;
        uint256 totalRaised;
        uint256 remainingForSale;
        uint256 timestamp;
    }
}

interface ITagDescriptor {
    function descriptor() external view returns (bytes8 tagId, string memory tag, string memory version);
}

interface IOpenFourModuleSchema {
    function moduleEncodeSchema() external pure returns (ModuleEncodeSchema memory);
}

interface IOpenFourTradeModule is ITagDescriptor {
    function init(address token, address fourCore, bytes calldata params, string calldata moduleVersion) external;
    function evaluate(OpenFourTypes.TradeContext calldata ctx)
        external
        view
        returns (OpenFourTypes.TradeResult memory result);
    function getInitParams() external view returns (bytes memory);
}

interface IOpenFourCustomDataModule is ITagDescriptor {
    function init(address token, address fourCore, bytes calldata params, string calldata moduleVersion) external;
    function afterHook(OpenFourTypes.TradeHookContext calldata ctx) external;
    function onMigrate(OpenFourTypes.MigrateHookContext calldata ctx) external;
}

interface IERC20Minimal {
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}
