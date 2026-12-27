// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @notice Minimal zero-dependency Foundry VM interface for self-contained tests.
interface Vm {
    function warp(uint256 newTimestamp) external;
    function roll(uint256 newHeight) external;
    function prank(address msgSender) external;
    function startPrank(address msgSender) external;
    function stopPrank() external;
    function deal(address who, uint256 newBalance) external;
    function addr(uint256 privateKey) external pure returns (address);
    function sign(uint256 privateKey, bytes32 digest) external pure returns (uint8 v, bytes32 r, bytes32 s);
    function expectRevert(bytes4 selector) external;
    function expectRevert() external;
}

abstract contract MiniTest {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function assertTrue(bool cond, string memory reason) internal pure {
        require(cond, reason);
    }

    function assertFalse(bool cond, string memory reason) internal pure {
        require(!cond, reason);
    }

    function assertEq(uint256 a, uint256 b, string memory reason) internal pure {
        require(a == b, reason);
    }

    function assertEq(address a, address b, string memory reason) internal pure {
        require(a == b, reason);
    }

    function assertEq(bytes32 a, bytes32 b, string memory reason) internal pure {
        require(a == b, reason);
    }

    function assertEq(string memory a, string memory b, string memory reason) internal pure {
        require(keccak256(bytes(a)) == keccak256(bytes(b)), reason);
    }

    function assertGt(uint256 a, uint256 b, string memory reason) internal pure {
        require(a > b, reason);
    }

    function assertGe(uint256 a, uint256 b, string memory reason) internal pure {
        require(a >= b, reason);
    }

    function assertLe(uint256 a, uint256 b, string memory reason) internal pure {
        require(a <= b, reason);
    }
}
